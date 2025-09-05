# worker_py/app/main.py
import os
import io
import json
import logging
import re
import uuid
from datetime import datetime
from typing import Dict, List, Optional, Any

import boto3
import pandas as pd
import numpy as np
from fastapi import FastAPI, Query, HTTPException, BackgroundTasks
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel
import redis
from openai import OpenAI
from sklearn.metrics.pairwise import cosine_similarity
import smtplib
from email.mime.text import MimeText
from email.mime.multipart import MimeMultipart
from rapidfuzz import fuzz

# Configure logging
logging.basicConfig(level=os.getenv("LOG_LEVEL", "INFO"))
logger = logging.getLogger(__name__)

app = FastAPI(title="DataCleanup Worker", version="1.0.0")

# CORS configuration
app.add_middleware(
    CORSMiddleware,
    allow_origins=os.getenv("CORS_ORIGINS", "*").split(","),
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

# Configuration
class Config:
    # DigitalOcean Spaces
    SPACES_ENDPOINT = os.getenv("DO_SPACES_ENDPOINT")
    SPACES_KEY = os.getenv("DO_SPACES_KEY")
    SPACES_SECRET = os.getenv("DO_SPACES_SECRET")
    SPACES_BUCKET = os.getenv("DO_SPACES_BUCKET")
    SPACES_REGION = os.getenv("DO_SPACES_REGION")
    
    # AI Services
    OPENAI_API_KEY = os.getenv("OPENAI_API_KEY")
    ANTHROPIC_API_KEY = os.getenv("ANTHROPIC_API_KEY")
    
    # Email
    EMAIL_PROVIDER = os.getenv("EMAIL_PROVIDER", "smtp")
    SENDGRID_API_KEY = os.getenv("SENDGRID_API_KEY")
    SMTP_HOST = os.getenv("SMTP_HOST")
    SMTP_PORT = int(os.getenv("SMTP_PORT", "587"))
    SMTP_USER = os.getenv("SMTP_USER")
    SMTP_PASSWORD = os.getenv("SMTP_PASSWORD")
    FROM_EMAIL = os.getenv("FROM_EMAIL")
    
    # Redis
    REDIS_URL = os.getenv("REDIS_URL", "redis://localhost:6379")

config = Config()

# Initialize services
s3_client = boto3.client(
    "s3",
    endpoint_url=f"https://{config.SPACES_ENDPOINT}",
    aws_access_key_id=config.SPACES_KEY,
    aws_secret_access_key=config.SPACES_SECRET,
    region_name=config.SPACES_REGION
)

openai_client = OpenAI(api_key=config.OPENAI_API_KEY) if config.OPENAI_API_KEY else None
redis_client = redis.from_url(config.REDIS_URL)

# Data models
class ProcessingOptions(BaseModel):
    use_ai: bool = False
    embeddings_dedupe: bool = False
    email_notification: Optional[str] = None
    ai_normalize_companies: bool = False
    ai_normalize_names: bool = False
    detect_schema: bool = True
    remove_duplicates: bool = True
    trim_whitespace: bool = True
    standardize_dates: bool = False

class ProcessingReport(BaseModel):
    job_id: str
    status: str
    rows_before: int
    rows_after: int
    duplicates_removed: int
    errors_fixed: int
    dedupe_pct: float
    processing_time_seconds: float
    schema: Dict[str, str]
    timestamp: str

# AI-powered data cleaning functions
def normalize_with_ai(values: List[str], field_type: str = "company") -> Dict[str, str]:
    """Normalize text values using OpenAI API"""
    if not openai_client or not values:
        return {v: v for v in values}
    
    try:
        prompt = f"""Normalize the following {field_type} names consistently. 
Return one normalized name per line in the same order:

{chr(10).join(values)}"""
        
        response = openai_client.chat.completions.create(
            model="gpt-4o-mini",
            messages=[{"role": "user", "content": prompt}],
            temperature=0,
            max_tokens=1000
        )
        
        normalized = response.choices[0].message.content.strip().split('\n')
        return dict(zip(values, normalized[:len(values)]))
    
    except Exception as e:
        logger.error(f"AI normalization failed: {e}")
        return {v: v for v in values}

def dedupe_with_embeddings(values: List[str], threshold: float = 0.9) -> List[str]:
    """Deduplicate using OpenAI embeddings for semantic similarity"""
    if not openai_client or len(values) <= 1:
        return values
    
    try:
        # Generate embeddings
        response = openai_client.embeddings.create(
            model="text-embedding-3-small",
            input=values
        )
        
        embeddings = np.array([d.embedding for d in response.data])
        
        # Compute similarity matrix
        similarity_matrix = cosine_similarity(embeddings)
        
        # Find duplicates
        to_keep = set(range(len(values)))
        for i in range(len(values)):
            for j in range(i + 1, len(values)):
                if similarity_matrix[i][j] > threshold and j in to_keep:
                    to_keep.discard(j)
        
        return [values[i] for i in sorted(to_keep)]
    
    except Exception as e:
        logger.error(f"Embedding deduplication failed: {e}")
        return values

def fuzzy_dedupe(df: pd.DataFrame, column: str, threshold: int = 85) -> pd.DataFrame:
    """Remove fuzzy duplicates using string similarity"""
    if column not in df.columns:
        return df
    
    seen = {}
    to_drop = []
    
    for idx, value in df[column].items():
        if pd.isna(value):
            continue
            
        value_str = str(value).strip()
        if not value_str:
            continue
            
        # Check against seen values
        is_duplicate = False
        for seen_value in seen:
            if fuzz.ratio(value_str.lower(), seen_value.lower()) > threshold:
                to_drop.append(idx)
                is_duplicate = True
                break
        
        if not is_duplicate:
            seen[value_str] = True
    
    return df.drop(to_drop)

def detect_schema(df: pd.DataFrame) -> Dict[str, str]:
    """Auto-detect column data types and purposes"""
    schema = {}
    
    for column in df.columns:
        sample_values = df[column].dropna().astype(str).head(20).tolist()
        
        if not sample_values:
            schema[column] = "Empty"
            continue
        
        # Email detection
        if all(re.match(r'^[^@]+@[^@]+\.[^@]+$', val) for val in sample_values):
            schema[column] = "Email"
        # Phone detection
        elif all(re.match(r'^[\+]?[\d\s\-\(\)]{7,}$', val) for val in sample_values):
            schema[column] = "Phone"
        # URL detection
        elif all(re.match(r'^https?://', val) for val in sample_values):
            schema[column] = "URL"
        # Date detection
        elif any(keyword in column.lower() for keyword in ['date', 'time', 'created', 'updated']):
            schema[column] = "Date"
        # Numeric detection
        elif df[column].dtype in ['int64', 'float64']:
            schema[column] = "Numeric"
        # Boolean detection
        elif set(df[column].dropna().astype(str).str.lower().unique()).issubset({'true', 'false', '1', '0', 'yes', 'no'}):
            schema[column] = "Boolean"
        else:
            schema[column] = "Text"
    
    return schema

def clean_dataframe(df: pd.DataFrame, options: ProcessingOptions) -> tuple[pd.DataFrame, Dict[str, Any]]:
    """Main data cleaning pipeline"""
    original_rows = len(df)
    duplicates_removed = 0
    errors_fixed = 0
    
    stats = {
        "original_shape": df.shape,
        "operations_performed": []
    }
    
    # Basic cleaning
    if options.trim_whitespace:
        df = df.applymap(lambda x: x.strip() if isinstance(x, str) else x)
        stats["operations_performed"].append("trimmed_whitespace")
    
    # Remove duplicates
    if options.remove_duplicates:
        before_dedupe = len(df)
        df = df.drop_duplicates()
        duplicates_removed = before_dedupe - len(df)
        stats["operations_performed"].append("removed_exact_duplicates")
    
    # AI-powered fuzzy deduplication
    if options.embeddings_dedupe and 'name' in df.columns.str.lower():
        name_col = next((col for col in df.columns if 'name' in col.lower()), None)
        if name_col:
            before_fuzzy = len(df)
            unique_names = dedupe_with_embeddings(df[name_col].dropna().unique().tolist())
            df = df[df[name_col].isin(unique_names)]
            duplicates_removed += before_fuzzy - len(df)
            stats["operations_performed"].append("ai_fuzzy_dedupe")
    
    # AI normalization
    if options.use_ai and options.ai_normalize_companies:
        company_cols = [col for col in df.columns if any(keyword in col.lower() for keyword in ['company', 'org', 'business'])]
        for col in company_cols:
            unique_values = df[col].dropna().unique().tolist()
            if unique_values:
                normalization_map = normalize_with_ai(unique_values, "company")
                df[col] = df[col].map(normalization_map).fillna(df[col])
                stats["operations_performed"].append(f"ai_normalized_{col}")
    
    if options.use_ai and options.ai_normalize_names:
        name_cols = [col for col in df.columns if any(keyword in col.lower() for keyword in ['name', 'contact', 'person'])]
        for col in name_cols:
            unique_values = df[col].dropna().unique().tolist()
            if unique_values:
                normalization_map = normalize_with_ai(unique_values, "person name")
                df[col] = df[col].map(normalization_map).fillna(df[col])
                stats["operations_performed"].append(f"ai_normalized_{col}")
    
    stats["final_shape"] = df.shape
    return df, stats

def send_email_notification(recipient: str, job_id: str, download_url: str, report: ProcessingReport):
    """Send email notification with processing results"""
    try:
        subject = f"DataCleanup Job {job_id} Complete"
        
        html_body = f"""
        <html>
        <body>
        <h2>Your data cleaning job is complete!</h2>
        <p><strong>Job ID:</strong> {job_id}</p>
        <p><strong>Processing Summary:</strong></p>
        <ul>
            <li>Rows processed: {report.rows_before:,} → {report.rows_after:,}</li>
            <li>Duplicates removed: {report.duplicates_removed:,} ({report.dedupe_pct:.1f}%)</li>
            <li>Errors fixed: {report.errors_fixed:,}</li>
            <li>Processing time: {report.processing_time_seconds:.1f} seconds</li>
        </ul>
        <p><strong>Download your cleaned file:</strong></p>
        <p><a href="{download_url}" style="background-color: #4CAF50; color: white; padding: 12px 20px; text-decoration: none; border-radius: 4px;">Download Cleaned File</a></p>
        <p><em>Note: This download link expires in 1 hour.</em></p>
        <hr>
        <p>Thanks for using DataCleanup!</p>
        </body>
        </html>
        """
        
        msg = MimeMultipart('alternative')
        msg['Subject'] = subject
        msg['From'] = config.FROM_EMAIL
        msg['To'] = recipient
        
        html_part = MimeText(html_body, 'html')
        msg.attach(html_part)
        
        # Send via SMTP
        with smtplib.SMTP(config.SMTP_HOST, config.SMTP_PORT) as server:
            server.starttls()
            server.login(config.SMTP_USER, config.SMTP_PASSWORD)
            server.send_message(msg)
        
        logger.info(f"Email notification sent to {recipient} for job {job_id}")
        
    except Exception as e:
        logger.error(f"Failed to send email notification: {e}")

# API endpoints
@app.get("/health")
async def health_check():
    return {
        "status": "healthy",
        "service": "datacleanup-worker",
        "timestamp": datetime.utcnow().isoformat(),
        "redis_connected": redis_client.ping(),
        "ai_available": openai_client is not None
    }

@app.post("/v1/process")
async def process_file(
    background_tasks: BackgroundTasks,
    key: str = Query(..., description="File key in Spaces"),
    use_ai: bool = Query(False, description="Enable AI-powered features"),
    embeddings_dedupe: bool = Query(False, description="Use AI embeddings for deduplication"),
    email: Optional[str] = Query(None, description="Email for completion notification"),
    ai_normalize_companies: bool = Query(False, description="Normalize company names with AI"),
    ai_normalize_names: bool = Query(False, description="Normalize person names with AI"),
):
    job_id = str(uuid.uuid4())
    start_time = datetime.utcnow()
    
    try:
        logger.info(f"Starting processing job {job_id} for key: {key}")
        
        # Download file from Spaces
        try:
            response = s3_client.get_object(Bucket=config.SPACES_BUCKET, Key=key)
            file_content = response['Body'].read()
        except Exception as e:
            raise HTTPException(status_code=404, detail=f"File not found: {str(e)}")
        
        # Detect file type and parse
        try:
            if key.lower().endswith('.csv'):
                df = pd.read_csv(io.BytesIO(file_content))
            elif key.lower().endswith(('.xlsx', '.xls')):
                df = pd.read_excel(io.BytesIO(file_content))
            elif key.lower().endswith('.json'):
                data = json.loads(file_content.decode('utf-8'))
                df = pd.json_normalize(data)
            else:
                raise HTTPException(status_code=400, detail="Unsupported file format")
        except Exception as e:
            raise HTTPException(status_code=400, detail=f"Failed to parse file: {str(e)}")
        
        # Set up processing options
        options = ProcessingOptions(
            use_ai=use_ai,
            embeddings_dedupe=embeddings_dedupe,
            email_notification=email,
            ai_normalize_companies=ai_normalize_companies,
            ai_normalize_names=ai_normalize_names
        )
        
        # Clean the data
        original_rows = len(df)
        cleaned_df, cleaning_stats = clean_dataframe(df, options)
        
        # Detect schema
        schema = detect_schema(cleaned_df)
        
        # Save cleaned file
        output_buffer = io.BytesIO()
        if key.lower().endswith('.csv'):
            cleaned_df.to_csv(output_buffer, index=False)
            content_type = 'text/csv'
        elif key.lower().endswith(('.xlsx', '.xls')):
            cleaned_df.to_excel(output_buffer, index=False)
            content_type = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
        else:
            cleaned_df.to_csv(output_buffer, index=False)
            content_type = 'text/csv'
        
        # Upload to processed/ prefix
        output_key = f"processed/{job_id}_{os.path.basename(key)}"
        s3_client.put_object(
            Bucket=config.SPACES_BUCKET,
            Key=output_key,
            Body=output_buffer.getvalue(),
            ContentType=content_type
        )
        
        # Generate processing report
        processing_time = (datetime.utcnow() - start_time).total_seconds()
        duplicates_removed = original_rows - len(cleaned_df)
        
        report = ProcessingReport(
            job_id=job_id,
            status="completed",
            rows_before=original_rows,
            rows_after=len(cleaned_df),
            duplicates_removed=duplicates_removed,
            errors_fixed=0,  # TODO: track actual errors fixed
            dedupe_pct=round((duplicates_removed / original_rows) * 100, 2) if original_rows > 0 else 0,
            processing_time_seconds=round(processing_time, 2),
            schema=schema,
            timestamp=datetime.utcnow().isoformat()
        )
        
        # Store report in Redis
        redis_client.setex(f"job:{job_id}", 3600, report.json())
        
        # Send email notification if requested
        if email:
            # Generate download URL (this would typically call the C API service)
            download_url = f"https://api.datacleanup.pro/v1/download-url?key={output_key}"
            background_tasks.add_task(send_email_notification, email, job_id, download_url, report)
        
        logger.info(f"Job {job_id} completed successfully")
        
        return {
            "job_id": job_id,
            "status": "completed",
            "result_key": output_key,
            "report": report.dict(),
            "cleaning_stats": cleaning_stats
        }
        
    except HTTPException:
        raise
    except Exception as e:
        logger.error(f"Job {job_id} failed: {str(e)}")
        raise HTTPException(status_code=500, detail=f"Processing failed: {str(e)}")

@app.get("/v1/job/{job_id}")
async def get_job_status(job_id: str):
    """Get job status and report"""
    try:
        report_data = redis_client.get(f"job:{job_id}")
        if not report_data:
            raise HTTPException(status_code=404, detail="Job not found")
        
        return json.loads(report_data)
    except Exception as e:
        raise HTTPException(status_code=500, detail=str(e))

if __name__ == "__main__":
    import uvicorn
    uvicorn.run(
        app,
        host=os.getenv("WORKER_HOST", "0.0.0.0"),
        port=int(os.getenv("WORKER_PORT", "8090")),
        reload=os.getenv("DEBUG", "false").lower() == "true"
    )
