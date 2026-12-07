/** @fileoverview OmaCap's menu bar item: the app's only lasting UI, since
 *  it has no Dock icon (LSUIElement). */
#pragma once

/// Adds the item to the menu bar for the rest of the process. GUI thread.
void installMenuBar();
