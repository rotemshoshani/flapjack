#!/bin/zsh
# Runs the unit tests. With only the Command Line Tools installed (no Xcode),
# SwiftPM needs to be told where Apple's Testing framework is.
cd "${0:h}"
dev=$(xcode-select -p)
flags=()
if [[ $dev == *CommandLineTools* ]]; then
  fw=$dev/Library/Developer/Frameworks
  lib=$dev/Library/Developer/usr/lib
  flags=(-Xswiftc -F -Xswiftc $fw -Xlinker -F -Xlinker $fw -Xlinker -rpath -Xlinker $fw -Xlinker -rpath -Xlinker $lib)
fi
swift test $flags "$@"
