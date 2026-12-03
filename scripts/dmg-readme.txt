SSBar — SteelSeries battery & control for the macOS menu bar
==============================================================

1. Drag SSBar.app onto the Applications folder shortcut.
2. Launch SSBar from Applications — its icon (headphones) appears
   in the menu bar.

If macOS refuses the first launch ("Apple could not verify SSBar") —
this build is ad-hoc signed and not notarized. Two ways to proceed:

  a) System Settings > Privacy & Security, scroll down and click
     "Open Anyway"; or
  b) run this in Terminal:
       xattr -dr com.apple.quarantine /Applications/SSBar.app

DISCLAIMER: unofficial software, not affiliated with SteelSeries.
Provided AS IS, NO WARRANTY — you use it entirely at your own risk.
The authors are not responsible for damaged hardware.
Source & docs: https://github.com/przybylku/ssbar
