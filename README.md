# IPv6Blocker

Unsigned arm64 iOS dylib that blocks IPv6 so apps use IPv4 only.

Inject it into a signed IPA. Inside that app, IPv6 sockets and IPv6 name
results fail, so the app falls back to IPv4. IPv4 connections are not changed.
The phone's own network settings are not changed.

## What it does

It uses fishhook (vendored in `fishhook.c` / `fishhook.h`, BSD-2-Clause, see
`LICENSE.fishhook`) to rebind libSystem symbols in the main binary, in every
loaded image, and in images loaded later (main binary, Foundation, CFNetwork
and so on):

- `socket(AF_INET6, ...)` returns `-1` with `errno = EAFNOSUPPORT`.
- `connect()` and `sendto()` to an `AF_INET6` address return `-1` with
  `errno = ENETUNREACH`.
- `getaddrinfo()` returns only IPv4 and other non-IPv6 entries. All `AF_INET6`
  entries are removed. If no IPv4 entry remains, it returns `EAI_NONAME`
  instead of letting the app connect over IPv6.
- `getaddrinfo()` with `hints->ai_family == AF_INET6` returns `EAI_NONAME`.

It logs one line at load and up to 16 block lines with `NSLog` (tag
`[IPv6Blocker]`). After that it is silent.

It fails safe: if a libSystem symbol cannot be found, IPv4 calls return an
error instead of crashing. If fishhook cannot rebind an image, that image is
skipped.

## Download

https://github.com/batmanut801-sketch/ipv6blocker/releases/latest/download/IPv6Blocker.dylib

The release tag is `dylib-<run number>` (for example `dylib-3`) and the release
title is `IPv6Blocker <tag>`. Each release has the asset `IPv6Blocker.dylib`.
The release notes list the git commit and the SHA256 hash of the dylib.

The current dylib is 67,464 bytes, SHA256:
`464692c808b1dbf5b28b9fe912369fd8e8c1eb3d6f350b44e904058d469ab375`.
Releases `dylib-2` and `dylib-3` have this same hash because the source code did
not change. The release notes of each release list the hash for that release.

To check a download on a Mac:

```sh
shasum -a 256 IPv6Blocker.dylib
```

## How it was built

GitHub Actions workflow: `.github/workflows/build.yml`. Runner: `macos-15-intel`.
Compiler:

```sh
xcrun -sdk iphoneos clang -arch arm64 \
  -miphoneos-version-min=13.0 \
  -dynamiclib \
  -fobjc-arc \
  -framework Foundation \
  -install_name @executable_path/IPv6Blocker.dylib \
  IPv6Blocker.m fishhook.c -o build/IPv6Blocker.dylib
```

The workflow first builds the iOS dylib and checks it with `file`, `lipo -info`,
`otool` and `shasum -a 256`. Then it builds the same source for the macOS
runner and runs `tests/block_test.c` against it. That test loads the dylib and
checks that `socket(AF_INET6)` fails with `EAFNOSUPPORT`, `connect` and `sendto`
to an IPv6 address fail with `ENETUNREACH`, `getaddrinfo` drops IPv6 results,
and IPv4 sockets and lookups still work. If a check fails, the job stops and no
release is made.

After the test, the workflow uploads the dylib as the artifact
`IPv6Blocker-dylib` and publishes the release `dylib-<run number>` with the
asset `IPv6Blocker.dylib`. The title is `IPv6Blocker <tag>`.

## How to inject it

1. Get a decrypted IPA of the app you want to change.
2. Unzip the IPA. Add `IPv6Blocker.dylib` to `Payload/<App>.app/`.
3. Add a load command to the app binary (`Payload/<App>.app/<App>`):
   `@executable_path/IPv6Blocker.dylib`. You can use `insert_dylib` or your
   signer's dylib option. With LCSign/FlareStore, add the dylib in the signer's
   dylib option.
4. Sign the IPA with your certificate (LCSign/FlareStore) and install it.
5. Repeat steps 2-4 for each app you want to use with IPv4 only.

The dylib is unsigned. Your signer signs it together with the app.

## How to test it

1. Install the re-signed app on an arm64 iPhone (iOS 13 or newer).
2. Check the load line. Connect the phone and open the device log, for example
   with `idevicesyslog` (libimobiledevice), and filter for `IPv6Blocker`:

   ```sh
   idevicesyslog | grep IPv6Blocker
   ```

   You should see `[IPv6Blocker] loaded, rebind=0 ...`. If `rebind=0`, the
   symbols were rebound. If `rebind` is not 0, the install still works, but
   check that the app uses IPv4.
3. Check that IPv6 is blocked. In the app, use a function that needs IPv6
   only, or a test view. A quick check from code inside the app (for example a
   small test hook or a debug menu):

   ```c
   int s = socket(AF_INET6, SOCK_STREAM, 0);      // expect -1, errno EAFNOSUPPORT
   struct addrinfo *res = NULL;
   int rc = getaddrinfo("ipv6.google.com", "443", NULL, &res); // expect non-zero
   ```

   A normal IPv4 request in the app, such as loading a web page, must still
   work.
4. Check with an IPv4-only network test: turn off Wi-Fi on the phone (use
   cellular or an IPv4-only router), or use a network tool that shows the
   connection type. The app's traffic must be IPv4. You can also watch the
   device log for `[IPv6Blocker] blocked ...` lines.

If an app has no IPv4 address for a server (IPv6-only server), the app cannot
connect to that server. That is expected.

## Limits

- The dylib has only an arm64 slice. It has not been tested inside a signed
  app on a real iPhone. The CI behavior test runs the same source as a macOS
  dylib, so it checks the hook logic, not the iOS build or the phone.
- Code inside libSystem itself (for example some low-level resolver calls)
  cannot be rebound with fishhook. This dylib rebinds the app, Foundation,
  CFNetwork and other app-side images.
- An app that uses its own DNS (for example DNS-over-HTTPS) does not go through
  `getaddrinfo`. Its IPv6 socket and connect calls are still blocked, but this
  dylib does not change that app's DNS queries.
- On an arm64e app, the dylib may not load or may not block. There is no arm64e
  slice.

## License

MIT. See [LICENSE](LICENSE). fishhook is BSD-2-Clause. See
[LICENSE.fishhook](LICENSE.fishhook).

I'm here helping the community and would appreciate your help. Venmo me at https://venmo.com/u/Frank-Contreras-80
