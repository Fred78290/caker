#!/usr/bin/env python3
"""Remove the folder references XcodeGen adds for local Swift packages.

XcodeGen puts every local package twice in the project: as a package (XCLocalSwiftPackageReference, what the target links)
and as a plain folder under a "Packages" group. The Xcode app opens the folder too, then refuses the package because "it is
already opened from another project or workspace" and the build fails with "Missing package product". xcodebuild doesn't
mind, so only the app shows it. Run by `xcodegen generate` (options.postGenCommand in project.yml).
"""
import re
import sys

path = sys.argv[1] if len(sys.argv) > 1 else "CakerMobile.xcodeproj/project.pbxproj"
text = open(path).read()

# Paths of the local packages.
packages = set(re.findall(r"isa = XCLocalSwiftPackageReference;\s*relativePath = \"?([^\";]+)\"?;", text))

# Folder references to one of them, and the groups that only held such references.
references = {
    ident
    for ident, body in re.findall(r"\t\t([0-9A-F]{24}) /\* [^*]+ \*/ = \{(isa = PBXFileReference;[^}]*)\};\n", text)
    if "lastKnownFileType = folder;" in body and re.search(r"path = \"?([^\";]+)\"?;", body).group(1) in packages
}

if not references:
    sys.exit(0)

for ident in references:
    text = re.sub(rf"\t\t{ident} /\* [^*]+ \*/ = \{{isa = PBXFileReference;[^}}]*\}};\n", "", text)
    text = re.sub(rf"\t+{ident} /\* [^*]+ \*/,\n", "", text)

# Groups left empty (XcodeGen's "Packages").
for ident in re.findall(r"\t\t([0-9A-F]{24}) /\* [^*]+ \*/ = \{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = \(\n\t\t\t\);", text):
    text = re.sub(rf"\t\t{ident} /\* [^*]+ \*/ = \{{\n\t\t\tisa = PBXGroup;.*?\n\t\t\}};\n", "", text, flags=re.S)
    text = re.sub(rf"\t+{ident} /\* [^*]+ \*/,\n", "", text)

open(path, "w").write(text)
