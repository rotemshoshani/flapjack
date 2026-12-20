#!/bin/zsh
# Builds Flapjack and puts it in Applications, replacing the version there. Windows keep their places.
set -e
cd "${0:h}"
./build.sh
pkill -TERM -f "Flapjack.app/Contents/MacOS/Flapjack" && sleep 2
rm -rf /Applications/Flapjack.app
mv Flapjack.app /Applications/Flapjack.app # moved, so there is only ever one Flapjack for macOS to find
open /Applications/Flapjack.app
echo "Installed /Applications/Flapjack.app"
/Applications/Flapjack.app/Contents/MacOS/Flapjack --start-at-login status
