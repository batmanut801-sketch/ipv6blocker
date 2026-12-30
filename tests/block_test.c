// block_test.c
// Host test for IPv6Blocker. Loads a dylib built from IPv6Blocker.m and checks
// that IPv6 socket and name-resolution calls fail while IPv4 still works.
//
// Usage: block_test <path-to-dylib>

#include <arpa/inet.h>
#include <dlfcn.h>
#include <errno.h>
#include <netdb.h>
#include <netinet/in.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

static int fails = 0;

static void check(const char *name, int ok, const char *detail) {
    if (ok) {
        printf("PASS %s\n", name);
    } else {
        printf("FAIL %s (%s)\n", name, detail);
        fails++;
    }
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: %s <dylib>\n", argv[0]);
        return 2;
    }

    void *handle = dlopen(argv[1], RTLD_NOW);
    if (!handle) {
        fprintf(stderr, "dlopen failed: %s\n", dlerror());
        return 2;
    }

    // 1. socket(AF_INET6) must fail with EAFNOSUPPORT.
    errno = 0;
    int s6 = socket(AF_INET6, SOCK_STREAM, 0);
    int e6 = errno;
    check("socket(AF_INET6)", s6 == -1 && e6 == EAFNOSUPPORT,
          "expected -1 / EAFNOSUPPORT");
    if (s6 >= 0) {
        close(s6);
    }

    // 2. An IPv4 socket must still work.
    errno = 0;
    int s4 = socket(AF_INET, SOCK_STREAM, 0);
    check("socket(AF_INET)", s4 >= 0, "IPv4 socket failed");

    // 3 and 4. connect() and sendto() to an AF_INET6 address must fail with
    // ENETUNREACH. The IPv4 socket fd is enough: the hook checks the family
    // before it calls the real function.
    if (s4 >= 0) {
        struct sockaddr_in6 a6;
        memset(&a6, 0, sizeof(a6));
        a6.sin6_family = AF_INET6;
        a6.sin6_addr = in6addr_loopback;
        a6.sin6_port = htons(80);

        errno = 0;
        int rc = connect(s4, (struct sockaddr *)&a6, sizeof(a6));
        check("connect(AF_INET6)", rc == -1 && errno == ENETUNREACH,
              "expected -1 / ENETUNREACH");

        char byte = 0;
        errno = 0;
        ssize_t n = sendto(s4, &byte, 1, 0, (struct sockaddr *)&a6,
                           sizeof(a6));
        check("sendto(AF_INET6)", n == -1 && errno == ENETUNREACH,
              "expected -1 / ENETUNREACH");

        close(s4);
    }

    // 5. getaddrinfo() for an IPv6-only name must return EAI_NONAME.
    struct addrinfo hints;
    struct addrinfo *res = NULL;
    memset(&hints, 0, sizeof(hints));
    hints.ai_flags = AI_NUMERICHOST;
    int gr = getaddrinfo("::1", "80", &hints, &res);
    if (res) {
        freeaddrinfo(res);
        res = NULL;
    }
    check("getaddrinfo(::1)", gr == EAI_NONAME, "expected EAI_NONAME");

    // 6. getaddrinfo() with hints->ai_family == AF_INET6 must return EAI_NONAME.
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_INET6;
    hints.ai_flags = AI_NUMERICHOST;
    gr = getaddrinfo("::1", "80", &hints, &res);
    if (res) {
        freeaddrinfo(res);
        res = NULL;
    }
    check("getaddrinfo(hints AF_INET6)", gr == EAI_NONAME,
          "expected EAI_NONAME");

    // 7. An IPv4 lookup must still return an AF_INET entry.
    memset(&hints, 0, sizeof(hints));
    hints.ai_flags = AI_NUMERICHOST;
    gr = getaddrinfo("127.0.0.1", "80", &hints, &res);
    int has_v4 = 0;
    for (struct addrinfo *ai = res; ai; ai = ai->ai_next) {
        if (ai->ai_family == AF_INET) {
            has_v4 = 1;
        }
    }
    if (res) {
        freeaddrinfo(res);
    }
    check("getaddrinfo(127.0.0.1)", gr == 0 && has_v4, "IPv4 lookup failed");

    dlclose(handle);

    if (fails) {
        printf("%d check(s) failed\n", fails);
        return 1;
    }
    printf("All checks passed\n");
    return 0;
}
