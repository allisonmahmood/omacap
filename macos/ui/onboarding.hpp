/** @fileoverview First run: getting Screen Recording granted before the
 *  first capture needs it. */
#pragma once

/// Shows the first-run window when OmaCap cannot capture the screen yet.
/// GUI thread.
void showOnboardingIfNeeded();
