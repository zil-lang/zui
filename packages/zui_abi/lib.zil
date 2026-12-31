// ZUI Shared ABI root module.
// Re-exporting via submodules: import zui_abi.geom, zui_abi.identity, zui_abi.color, zui_abi.input, zui_abi.lifecycle.

import geom;
import identity;
import color;
import input;
import lifecycle;
import text_types;

pub fn abi_version() -> u32 {
    return 602u32;
}
