// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-PixelStereo-Commercial
#pragma once
#ifdef __cplusplus
extern "C" {
#endif
/// A table of every pxs_* function, so the linker keeps them for dart:ffi (see tool/gen_keep.py).
void *const *pxs_flutter_keep(int *count);
#ifdef __cplusplus
}
#endif
