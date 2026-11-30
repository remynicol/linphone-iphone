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
# The hosted qualification tests call the SDK C API directly. Imports alone
# do not link the native symbols: give the unit-test bundle its own package
# product dependency and Frameworks build-file entry, only in this CI checkout.
test_product_id = "A8C6F6000000000000000001"
test_build_id = "A8C6F6000000000000000002"
assert test_product_id not in text and test_build_id not in text
def insert_once(anchor, replacement):
    global text
    assert text.count(anchor) == 1, anchor
    text = text.replace(anchor, replacement, 1)
insert_once("/* Begin PBXBuildFile section */\n",
    "/* Begin PBXBuildFile section */\n"
    f"\t\t{test_build_id} /* linphonesw in Frameworks */ = "
    f"{{isa = PBXBuildFile; productRef = {test_product_id} /* linphonesw */; }};\n")
frameworks = ("\t\tC6E408AC2F8E1A33003E0F8C /* Frameworks */ = {\n"
              "\t\t\tisa = PBXFrameworksBuildPhase;\n"
              "\t\t\tbuildActionMask = 2147483647;\n"
              "\t\t\tfiles = (\n")
insert_once(frameworks, frameworks + f"\t\t\t\t{test_build_id} /* linphonesw in Frameworks */,\n")
target = "\t\t\tname = LinphoneAppTests;\n\t\t\tpackageProductDependencies = (\n"
insert_once(target, target + f"\t\t\t\t{test_product_id} /* linphonesw */,\n")
products = "/* Begin XCSwiftPackageProductDependency section */\n"
insert_once(products, products +
    f"\t\t{test_product_id} /* linphonesw */ = {{\n"
    "\t\t\tisa = XCSwiftPackageProductDependency;\n"
    f'\t\t\tpackage = {package_id} /* XCLocalSwiftPackageReference "linphone-sdk-swift-ios" */;\n'
    "\t\t\tproductName = linphonesw;\n"
    "\t\t};\n")
# SwiftPM links the linphonesw product into this hosted bundle, but the
# native linphone framework is not re-exported by that product. Link it
# directly using the PackageFrameworks search paths supplied by Xcode.
for config_id, config_name in (('C6E408B62F8E1A33003E0F8C', 'Debug'),
                               ('C6E408B72F8E1A33003E0F8C', 'Release')):
    settings = (f"\t\t{config_id} /* {config_name} */ = {{\n"
                "\t\t\tisa = XCBuildConfiguration;\n"
                "\t\t\tbuildSettings = {\n")
    insert_once(settings, settings +
        '\t\t\t\tOTHER_LDFLAGS = ("$(inherited)", "-framework", linphone);\n')
project.write_text(text)
resolved = pathlib.Path("LinphoneApp.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
pins = json.loads(resolved.read_text())
pins["pins"] = [p for p in pins["pins"] if p["identity"] != "linphone-sdk-swift-ios"]
resolved.write_text(json.dumps(pins, indent=2) + "\n")
print("Local SDK package configured:", package)
