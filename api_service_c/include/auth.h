#ifndef AUTH_H
#define AUTH_H

#include <stdbool.h>

// JWT validation prototype
bool validate_jwt(const char *token, const char *secret);

// Utility to extract Bearer token from "Authorization" header
char *extract_bearer_token(const char *auth_header);

#endif // AUTH_H
