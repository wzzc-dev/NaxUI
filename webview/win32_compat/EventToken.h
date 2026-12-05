/* Minimal EventToken.h for compiling the pinned WebView2 SDK with MinGW.
 *
 * WebView2.h only needs EventRegistrationToken, but the SDK includes
 * <EventToken.h>.  The MSYS2 copy is not guaranteed to exist on CI, and the
 * Windows SDK copy pulls in rpc.h/rpcndr.h.  Keep this ABI-compatible struct
 * local so the Windows WebView2 build depends only on the pinned SDK plus
 * Zig's MinGW headers.
 */
#ifndef __eventtoken_h__
#define __eventtoken_h__

#include <stdint.h>

typedef struct EventRegistrationToken {
    int64_t value;
} EventRegistrationToken;

#endif
