extern "C" int native_answer();

int main() { return native_answer() == 42 ? 0 : 1; }
