#ifndef CONFIG_H
#define CONFIG_H

// Holds configuration for the API service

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

// Global config instance
extern Config config;

// Load config from environment variables
int load_config(void);

#endif // CONFIG_H
