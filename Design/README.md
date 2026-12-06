# Design

`icon-v4/` holds the app icon exactly as it ships: `nib.svg` is the vector source,
and `nib_<size>.png` are its renders. Copy those into
`Sources/Resources/Assets.xcassets/AppIcon.appiconset/` when the icon changes —
the asset catalog is what `actool` compiles into `Assets.car`, which is what the
app actually wears.

There is deliberately no `.icns` here. It was a second, hand-built copy of the
same artwork that nothing in the build read, so it could only ever drift away
from the app icon it was supposed to describe.
