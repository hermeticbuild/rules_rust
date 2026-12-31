#define STRINGIFY_IMPL(x) #x
#define STRINGIFY(x) STRINGIFY_IMPL(x)

#if __has_include(STRINGIFY(CONFIG_HEADER))
#include STRINGIFY(CONFIG_HEADER)
#else
#define CONFIG_VALUE 7
#endif
