// Window-server functions that AppKit has no public API for.
//
// The blur radius behind a see-through window can only be set this way; it is
// the same call terminals such as iTerm2, WezTerm and Kaku use.
#ifndef CGS_PRIVATE_H
#define CGS_PRIVATE_H

#include <CoreGraphics/CoreGraphics.h>

typedef int CGSConnectionID;

extern CGSConnectionID CGSMainConnectionID(void);

/// Blurs what is behind the window. `radius` 0 turns the blur off.
///
/// `radius` must be declared 64 bits wide, as the system reads it. Declared as
/// a 32-bit `int`, the upper half is whatever was in the register, and the
/// window gets a blur so strong that everything behind it becomes one flat colour.
extern CGError CGSSetWindowBackgroundBlurRadius(CGSConnectionID connection, uint32_t windowNumber, uint64_t radius);

#endif
