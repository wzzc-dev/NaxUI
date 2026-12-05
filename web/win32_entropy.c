// Windows implementations of POSIX getentropy() and fsync() for the Nax Web
// runtime.
//
// web/web.n uses libc.getentropy() for unpredictable session tokens.  Linux
// glibc and macOS provide it, but the pinned Nax Windows runtime does not.
// This object is linked into Windows Web targets only and obtains system
// entropy through BCryptGenRandom, which Windows 10/11 exposes in bcrypt.dll.
// The pinned runtime also lacks fsync; _commit provides the same flush-to-disk
// guarantee for the private users/sessions files.

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <errno.h>
#include <io.h>
#include <stddef.h>
#include <stdint.h>

#define BCRYPT_USE_SYSTEM_PREFERRED_RNG 0x00000002UL

typedef LONG NTSTATUS;
typedef NTSTATUS (WINAPI *BCryptGenRandomFn)(void *algorithm,
                                             unsigned char *buffer,
                                             unsigned long length,
                                             unsigned long flags);

int getentropy(void *buffer, size_t length) {
    if (length > 256) {
        errno = EIO;
        return -1;
    }
    if (length == 0) {
        return 0;
    }
    if (buffer == NULL) {
        errno = EFAULT;
        return -1;
    }

    HMODULE bcrypt = LoadLibraryW(L"bcrypt.dll");
    if (bcrypt == NULL) {
        errno = EIO;
        return -1;
    }
    BCryptGenRandomFn generate = (BCryptGenRandomFn)(uintptr_t)
        GetProcAddress(bcrypt, "BCryptGenRandom");
    if (generate == NULL) {
        FreeLibrary(bcrypt);
        errno = EIO;
        return -1;
    }

    NTSTATUS status = generate(NULL, (unsigned char *)buffer,
                               (unsigned long)length,
                               BCRYPT_USE_SYSTEM_PREFERRED_RNG);
    FreeLibrary(bcrypt);
    if (status < 0) {
        errno = EIO;
        return -1;
    }
    return 0;
}

int fsync(int fd) {
    return _commit(fd);
}
