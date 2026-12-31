# Overhead FBT

iPhone app that tracks a person lying on a bed from an overhead camera. Three output modes:
standalone, VRChat OSC, and SlimeVR Server.

## Install
The IPA is unsigned. Sideload it with AltStore, SideStore or Sideloadly.

## Set up
1. Mount the phone above the bed, portrait, looking straight down.
2. Calibration: drag the four markers onto the mattress corners and enter the measurements.
3. Lie flat and capture body proportions.
4. Start tracking.

## VRChat (Quest standalone or PC)
See the VRChat screen in the app. Docs: https://docs.vrchat.com/docs/osc-trackers

## SlimeVR
See [docs/slimevr.md](docs/slimevr.md).

## Lower body from an angle
Turn on **Settings → Lower body only**. The camera can then view the bed from the side or at a slant.
Calibrate the four corners after fixing the phone in place, and enter the real bed size.

## Two phones
Install the same IPA on both. On the camera phone open **Use this phone as the camera**. On the other,
turn on **Settings → Use another phone as the camera** and type the pairing code. Video goes directly
between the phones over your Wi-Fi, encrypted. If the camera phone is the faster one, turn on
**Run tracking on this phone** there; settings and outputs stay on the other phone.

## Standing mode
Set **Settings → Tracking → Standing**. Stand the phone upright about waist height, 2–3 m away, with your
whole body in view, and face it. Depth is estimated from how much each limb is foreshortened, and knees
are assumed to bend forwards. Facing toward or away is followed; side-on turns are not.

## Limits
* From one angled camera a raised knee can be ambiguous; legs stacked or under blankets may drop out.
* Height above the mattress is estimated from foreshortening, with Vision 3D as a hint.
* Vision was trained mostly on upright people. Prone and side lying, and blankets, will be weaker.
* No twist (wrist or ankle rotation) can be measured; limb rotations are derived from bone directions.
* No custom Core ML model is included.
* VRChat OSC cannot confirm reception.

## Build
GitHub Actions runs the tests against a real SlimeVR Server and produces the IPA.
Local: `brew install xcodegen && xcodegen generate`.
