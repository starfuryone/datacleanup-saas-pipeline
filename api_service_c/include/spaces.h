#ifndef SPACES_H
#define SPACES_H

// Functions for DigitalOcean Spaces operations

// Generate a presigned URL for a given key and method
char* generate_presigned_url(const char* method, const char* key, int expires);

// Upload helper (stub for future expansion)
int upload_to_spaces(const char* key, const char* filepath);

// Download helper (stub for future expansion)
int download_from_spaces(const char* key, const char* filepath);

#endif // SPACES_H
