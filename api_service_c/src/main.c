// api_service_c/src/main.c
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <microhttpd.h>
#include <openssl/hmac.h>
#include <openssl/sha.h>
#include <curl/curl.h>
#include <json-c/json.h>
#include "../include/config.h"
#include "../include/auth.h"
#include "../include/spaces.h"

#define PORT 8080
#define MAX_URL_SIZE 2048
#define MAX_JSON_SIZE 1024

// Response structure for HTTP requests
struct APIResponse {
    char *data;
    size_t size;
};

// Configuration loaded from environment
typedef struct {
    char *spaces_key;
    char *spaces_secret;
    char *spaces_endpoint;
    char *spaces_bucket;
    char *spaces_region;
    char *jwt_secret;
    char *cors_origins;
    int port;
} Config;

static Config config = {0};

// Load configuration from environment variables
int load_config() {
    config.spaces_key = getenv("DO_SPACES_KEY");
    config.spaces_secret = getenv("DO_SPACES_SECRET");
    config.spaces_endpoint = getenv("DO_SPACES_ENDPOINT");
    config.spaces_bucket = getenv("DO_SPACES_BUCKET");
    config.spaces_region = getenv("DO_SPACES_REGION");
    config.jwt_secret = getenv("JWT_SECRET");
    config.cors_origins = getenv("CORS_ORIGINS");
    
    char *port_str = getenv("API_PORT");
    config.port = port_str ? atoi(port_str) : PORT;
    
    if (!config.spaces_key || !config.spaces_secret || !config.spaces_endpoint || 
        !config.spaces_bucket || !config.jwt_secret) {
        fprintf(stderr, "Missing required environment variables\n");
        return -1;
    }
    
    return 0;
}

// Generate presigned URL for DigitalOcean Spaces
char* generate_presigned_url(const char* method, const char* key, int expires) {
    char *url = malloc(MAX_URL_SIZE);
    char timestamp[32];
    char string_to_sign[512];
    char auth_header[256];
    
    time_t now = time(NULL) + expires;
    strftime(timestamp, sizeof(timestamp), "%a, %d %b %Y %H:%M:%S GMT", gmtime(&now));
    
    // Create string to sign
    snprintf(string_to_sign, sizeof(string_to_sign), 
        "%s\n\n\n%ld\n/%s/%s", 
        method, now, config.spaces_bucket, key);
    
    // Generate HMAC-SHA1 signature
    unsigned char digest[SHA_DIGEST_LENGTH];
    unsigned int digest_len;
    
    HMAC(EVP_sha1(), config.spaces_secret, strlen(config.spaces_secret),
         (unsigned char*)string_to_sign, strlen(string_to_sign), digest, &digest_len);
    
    // Base64 encode signature
    char signature_b64[64];
    EVP_EncodeBlock((unsigned char*)signature_b64, digest, digest_len);
    
    // Build presigned URL
    snprintf(url, MAX_URL_SIZE,
        "https://%s/%s?AWSAccessKeyId=%s&Expires=%ld&Signature=%s",
        config.spaces_endpoint, key, config.spaces_key, now, signature_b64);
    
    return url;
}

// Handle CORS preflight
enum MHD_Result handle_options(struct MHD_Connection *connection) {
    struct MHD_Response *response = MHD_create_response_from_buffer(0, "", MHD_RESPMEM_PERSISTENT);
    
    MHD_add_response_header(response, "Access-Control-Allow-Origin", "*");
    MHD_add_response_header(response, "Access-Control-Allow-Methods", "GET, POST, OPTIONS");
    MHD_add_response_header(response, "Access-Control-Allow-Headers", "Content-Type, Authorization");
    MHD_add_response_header(response, "Access-Control-Max-Age", "86400");
    
    enum MHD_Result ret = MHD_queue_response(connection, MHD_HTTP_OK, response);
    MHD_destroy_response(response);
    return ret;
}

// Handle upload URL request
enum MHD_Result handle_upload_url(struct MHD_Connection *connection, const char *key) {
    if (!key || strlen(key) == 0) {
        const char *error = "{\"error\":\"Missing key parameter\"}";
        struct MHD_Response *response = MHD_create_response_from_buffer(
            strlen(error), (void*)error, MHD_RESPMEM_PERSISTENT);
        MHD_add_response_header(response, "Content-Type", "application/json");
        enum MHD_Result ret = MHD_queue_response(connection, MHD_HTTP_BAD_REQUEST, response);
        MHD_destroy_response(response);
        return ret;
    }
    
    char full_key[256];
    snprintf(full_key, sizeof(full_key), "uploads/%s", key);
    
    char *presigned_url = generate_presigned_url("PUT", full_key, 3600); // 1 hour expiry
    
    char json_response[MAX_JSON_SIZE];
    snprintf(json_response, sizeof(json_response),
        "{\"upload_url\":\"%s\",\"key\":\"%s\",\"expires_in\":3600}", 
        presigned_url, full_key);
    
    struct MHD_Response *response = MHD_create_response_from_buffer(
        strlen(json_response), json_response, MHD_RESPMEM_MUST_COPY);
    
    MHD_add_response_header(response, "Content-Type", "application/json");
    MHD_add_response_header(response, "Access-Control-Allow-Origin", "*");
    
    enum MHD_Result ret = MHD_queue_response(connection, MHD_HTTP_OK, response);
    MHD_destroy_response(response);
    free(presigned_url);
    return ret;
}

// Handle download URL request
enum MHD_Result handle_download_url(struct MHD_Connection *connection, const char *key) {
    if (!key || strlen(key) == 0) {
        const char *error = "{\"error\":\"Missing key parameter\"}";
        struct MHD_Response *response = MHD_create_response_from_buffer(
            strlen(error), (void*)error, MHD_RESPMEM_PERSISTENT);
        MHD_add_response_header(response, "Content-Type", "application/json");
        enum MHD_Result ret = MHD_queue_response(connection, MHD_HTTP_BAD_REQUEST, response);
        MHD_destroy_response(response);
        return ret;
    }
    
    char *presigned_url = generate_presigned_url("GET", key, 3600); // 1 hour expiry
    
    char json_response[MAX_JSON_SIZE];
    snprintf(json_response, sizeof(json_response),
        "{\"download_url\":\"%s\",\"key\":\"%s\",\"expires_in\":3600}", 
        presigned_url, key);
    
    struct MHD_Response *response = MHD_create_response_from_buffer(
        strlen(json_response), json_response, MHD_RESPMEM_MUST_COPY);
    
    MHD_add_response_header(response, "Content-Type", "application/json");
    MHD_add_response_header(response, "Access-Control-Allow-Origin", "*");
    
    enum MHD_Result ret = MHD_queue_response(connection, MHD_HTTP_OK, response);
    MHD_destroy_response(response);
    free(presigned_url);
    return ret;
}

// Main HTTP request handler
enum MHD_Result request_handler(void *cls, struct MHD_Connection *connection,
                               const char *url, const char *method,
                               const char *version, const char *upload_data,
                               size_t *upload_data_size, void **con_cls) {
    
    // Handle CORS preflight
    if (strcmp(method, "OPTIONS") == 0) {
        return handle_options(connection);
    }
    
    // Only handle GET requests
    if (strcmp(method, "GET") != 0) {
        const char *error = "{\"error\":\"Method not allowed\"}";
        struct MHD_Response *response = MHD_create_response_from_buffer(
            strlen(error), (void*)error, MHD_RESPMEM_PERSISTENT);
        enum MHD_Result ret = MHD_queue_response(connection, MHD_HTTP_METHOD_NOT_ALLOWED, response);
        MHD_destroy_response(response);
        return ret;
    }
    
    // Parse query parameters
    const char *key = MHD_lookup_connection_value(connection, MHD_GET_ARGUMENT_KIND, "key");
    
    // Route requests
    if (strcmp(url, "/v1/upload-url") == 0) {
        return handle_upload_url(connection, key);
    } else if (strcmp(url, "/v1/download-url") == 0) {
        return handle_download_url(connection, key);
    } else if (strcmp(url, "/health") == 0) {
        const char *health = "{\"status\":\"healthy\",\"service\":\"datacleanup-api\"}";
        struct MHD_Response *response = MHD_create_response_from_buffer(
            strlen(health), (void*)health, MHD_RESPMEM_PERSISTENT);
        MHD_add_response_header(response, "Content-Type", "application/json");
        enum MHD_Result ret = MHD_queue_response(connection, MHD_HTTP_OK, response);
        MHD_destroy_response(response);
        return ret;
    }
    
    // 404 for unknown routes
    const char *not_found = "{\"error\":\"Not found\"}";
    struct MHD_Response *response = MHD_create_response_from_buffer(
        strlen(not_found), (void*)not_found, MHD_RESPMEM_PERSISTENT);
    enum MHD_Result ret = MHD_queue_response(connection, MHD_HTTP_NOT_FOUND, response);
    MHD_destroy_response(response);
    return ret;
}

int main() {
    if (load_config() != 0) {
        fprintf(stderr, "Failed to load configuration\n");
        return 1;
    }
    
    printf("Starting DataCleanup API service on port %d\n", config.port);
    printf("Spaces endpoint: %s\n", config.spaces_endpoint);
    printf("Bucket: %s\n", config.spaces_bucket);
    
    struct MHD_Daemon *daemon = MHD_start_daemon(
        MHD_USE_THREAD_PER_CONNECTION,
        config.port,
        NULL, NULL,
        &request_handler, NULL,
        MHD_OPTION_END
    );
    
    if (daemon == NULL) {
        fprintf(stderr, "Failed to start HTTP daemon\n");
        return 1;
    }
    
    printf("API service running. Press Enter to stop.\n");
    getchar();
    
    MHD_stop_daemon(daemon);
    return 0;
}
