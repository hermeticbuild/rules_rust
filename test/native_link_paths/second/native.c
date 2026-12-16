extern int rust_from_native(void);
extern int rust_only_from_native(void);

int native_second(void) { return 2 + rust_from_native() + rust_only_from_native(); }
