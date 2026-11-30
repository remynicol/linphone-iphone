#!/usr/bin/env python3
"""Use the custom SDK package for all app targets in a disposable CI checkout."""
import json
import pathlib
import re
import sys

package = pathlib.Path(sys.argv[1]).resolve()
assert (package / "Package.swift").is_file(), package
project = pathlib.Path("LinphoneApp.xcodeproj/project.pbxproj")
text = project.read_text()
old_id = "C618BF542D75CA03005A00E0"
package_id = "D7C158003090B00300F678AF"
for object_id in (old_id, package_id):
    pattern = rf"(?ms)^\t\t{object_id} /\* XCRemoteSwiftPackageReference \"linphone-sdk-swift-ios\" \*/ = \{{\n.*?^\t\t\}};\n"
    text, count = re.subn(pattern, "", text)
    assert count == 1, (object_id, count)
text = text.replace(old_id + ' /* XCRemoteSwiftPackageReference "linphone-sdk-swift-ios" */',
                    package_id + ' /* XCLocalSwiftPackageReference "linphone-sdk-swift-ios" */')
text = text.replace(package_id + ' /* XCRemoteSwiftPackageReference "linphone-sdk-swift-ios" */',
                    package_id + ' /* XCLocalSwiftPackageReference "linphone-sdk-swift-ios" */')
anchor = "/* Begin XCRemoteSwiftPackageReference section */"
assert text.count(anchor) == 1
local = ('/* Begin XCLocalSwiftPackageReference section */\n'
         f'\t\t{package_id} /* XCLocalSwiftPackageReference "linphone-sdk-swift-ios" */ = {{\n'
         '\t\t\tisa = XCLocalSwiftPackageReference;\n'
         f'\t\t\trelativePath = "{package}";\n'
         '\t\t};\n'
         '/* End XCLocalSwiftPackageReference section */\n\n')
text = text.replace(anchor, local + anchor)
assert "linphone-sdk-swift-ios.git" not in text
project.write_text(text)
resolved = pathlib.Path("LinphoneApp.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
pins = json.loads(resolved.read_text())
pins["pins"] = [p for p in pins["pins"] if p["identity"] != "linphone-sdk-swift-ios"]
resolved.write_text(json.dumps(pins, indent=2) + "\n")
print("Local SDK package configured:", package)
