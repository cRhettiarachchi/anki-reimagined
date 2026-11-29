#pragma once
typedef struct ARBackend ARBackend;
ARBackend *ar_create(void);
char *ar_call(const ARBackend *handle, const char *request);
void ar_free_string(char *response);
void ar_destroy(ARBackend *handle);
