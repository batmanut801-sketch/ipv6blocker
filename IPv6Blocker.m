// IPv6Blocker.m
// Unsigned arm64 iOS dylib that blocks IPv6 so an injected app uses IPv4 only.
//
// It uses fishhook (BSD-2-Clause, see LICENSE.fishhook) to rebind libSystem
// symbols in the main binary and every loaded image:
//   - socket(AF_INET6, ...)                -> -1, errno EAFNOSUPPORT
//   - connect()/sendto() to an AF_INET6 addr -> -1, errno ENETUNREACH
//   - getaddrinfo() results                -> AF_INET6 entries removed;
//                                             EAI_NONAME if only IPv6 exists
// IPv4 calls go to the original libSystem functions unchanged.

#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <errno.h>
#import <netdb.h>
#import <netinet/in.h>
#import <sys/socket.h>
#import <sys/types.h>

#import "fishhook.h"

typedef int (*socket_fn_t)(int, int, int);
typedef int (*connect_fn_t)(int, const struct sockaddr *, socklen_t);
typedef ssize_t (*sendto_fn_t)(int, const void *, size_t, int,
                               const struct sockaddr *, socklen_t);
typedef int (*getaddrinfo_fn_t)(const char *, const char *,
                                const struct addrinfo *, struct addrinfo **);

static socket_fn_t orig_socket;
static connect_fn_t orig_connect;
static sendto_fn_t orig_sendto;
static getaddrinfo_fn_t orig_getaddrinfo;

static int blocked_count = 0;

// Cheap rate-limited log: the first few blocks only, then silent.
static void log_block(const char *what) {
    int n = __atomic_fetch_add(&blocked_count, 1, __ATOMIC_RELAXED);
    if (n < 16) {
        NSLog(@"[IPv6Blocker] blocked %s()", what);
    }
}

static int replacement_socket(int domain, int type, int protocol) {
    if (domain == AF_INET6) {
        log_block("socket");
        errno = EAFNOSUPPORT;
        return -1;
    }
    if (!orig_socket) {
        errno = ENOSYS;
        return -1;
    }
    return orig_socket(domain, type, protocol);
}

static int replacement_connect(int sockfd, const struct sockaddr *addr,
                               socklen_t addrlen) {
    if (addr && addr->sa_family == AF_INET6) {
        log_block("connect");
        errno = ENETUNREACH;
        return -1;
    }
    if (!orig_connect) {
        errno = ENOSYS;
        return -1;
    }
    return orig_connect(sockfd, addr, addrlen);
}

static ssize_t replacement_sendto(int sockfd, const void *buf, size_t len,
                                  int flags, const struct sockaddr *dest_addr,
                                  socklen_t addrlen) {
    if (dest_addr && dest_addr->sa_family == AF_INET6) {
        log_block("sendto");
        errno = ENETUNREACH;
        return -1;
    }
    if (!orig_sendto) {
        errno = ENOSYS;
        return -1;
    }
    return orig_sendto(sockfd, buf, len, flags, dest_addr, addrlen);
}

static int replacement_getaddrinfo(const char *node, const char *service,
                                   const struct addrinfo *hints,
                                   struct addrinfo **res) {
    if (!orig_getaddrinfo) {
        return EAI_FAIL;
    }
    if (hints && hints->ai_family == AF_INET6) {
        log_block("getaddrinfo");
        return EAI_NONAME;
    }
    if (!res) {
        return EAI_FAIL;
    }
    struct addrinfo *list = NULL;
    int rc = orig_getaddrinfo(node, service, hints, &list);
    if (rc != 0 || !list) {
        return rc;
    }

    // Unlink AF_INET6 entries. Do not free them one by one: they stay owned
    // by the getaddrinfo allocation, so this is safe on every iOS version.
    struct addrinfo *kept = NULL;
    struct addrinfo *kept_tail = NULL;
    struct addrinfo *cur = list;
    while (cur) {
        struct addrinfo *next = cur->ai_next;
        if (cur->ai_family != AF_INET6) {
            cur->ai_next = NULL;
            if (kept_tail) {
                kept_tail->ai_next = cur;
            } else {
                kept = cur;
            }
            kept_tail = cur;
        }
        cur = next;
    }

    if (!kept) {
        // No list entry was relinked, so the original list is intact.
        freeaddrinfo(list);
        log_block("getaddrinfo(ipv6-only)");
        return EAI_NONAME;
    }
    *res = kept;
    return 0;
}

__attribute__((constructor))
static void IPv6BlockerInit(void) {
    // Resolve the real libSystem functions first, so IPv4 never goes through
    // a missing pointer and our own calls cannot loop back into the hooks.
    orig_socket = (socket_fn_t)dlsym(RTLD_NEXT, "socket");
    orig_connect = (connect_fn_t)dlsym(RTLD_NEXT, "connect");
    orig_sendto = (sendto_fn_t)dlsym(RTLD_NEXT, "sendto");
    orig_getaddrinfo = (getaddrinfo_fn_t)dlsym(RTLD_NEXT, "getaddrinfo");

    struct rebinding rebinds[] = {
        {"socket", (void *)replacement_socket, (void **)&orig_socket},
        {"connect", (void *)replacement_connect, (void **)&orig_connect},
        {"sendto", (void *)replacement_sendto, (void **)&orig_sendto},
        {"getaddrinfo", (void *)replacement_getaddrinfo,
         (void **)&orig_getaddrinfo},
    };
    int rc = rebind_symbols(rebinds, sizeof(rebinds) / sizeof(rebinds[0]));

    NSLog(@"[IPv6Blocker] loaded, rebind=%d socket=%p connect=%p sendto=%p "
           "getaddrinfo=%p",
          rc, (void *)orig_socket, (void *)orig_connect, (void *)orig_sendto,
          (void *)orig_getaddrinfo);
}
