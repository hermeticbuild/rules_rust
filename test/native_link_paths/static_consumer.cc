extern "C" int native_answer();
extern "C" int native_always_only();

int main() { return native_answer() == 42 && native_always_only() == 7 ? 0 : 1; }
