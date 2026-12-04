import Foundation
import SnapperKit

// Key names and default shortcuts follow the machine's keyboard layout; the suite pins the US one
// so its expectations hold on a Dvorak or AZERTY machine too.
KeyboardLayout.followsSystemLayout = false

CaptureArgumentTests.run()
FilenameTests.run()
HotkeyTests.run()
TextAssemblerTests.run()
MarkupTests.run()
DefaultsTests.run()
UpdateTests.run()
UninstallTests.run()
HistoryTests.run()
RecordingTests.run()
Harness.finish()
