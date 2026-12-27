# SlimeVR integration

Verified against SlimeVR Server v21.1.0 (source commit 83941fd).

## Why VMC input
| Route | Result |
|---|---|
| Tracker UDP protocol (port 6969) | Built for IMUs; using it would mean inventing sensor readings. Not used. |
| SteamVR feeder bridge | A local Unix socket / named pipe, not reachable from a phone. |
| VRChat OSC / OSC router | Outputs or forwarding, not tracker input. |
| **VMC input** (`/VMC/Ext/Tra/Pos`, UDP 39540) | Registers one tracker per name with position and rotation. Used. |

`server/core/.../osc/VMCHandler.kt` is the server side.

## Data
* Position: arguments are `(x, y, -z)` of the server position.
* Rotation: arguments `(x, y, -z, -w)` of the raw quaternion.
* On assignment the server applies a default mounting yaw per body part
  (`TrackerPosition.defaultMounting`). The app cancels it, so the bone gets the estimated rotation.

## Confirmation
UDP has no reply, so the app polls the server's SolarXR WebSocket API (port 21110) and only
shows Connected when the server reports the trackers as OK. It assigns body parts with
`AssignTrackerRequest`.

## What the server does with it
SlimeVR's solver builds the skeleton from **rotations** and your SlimeVR body proportions,
rooted at the head tracker or HMD. Positions of the other trackers are not used by the solver.
So set your proportions in SlimeVR.

## Setup
1. SlimeVR Server on a PC on the same Wi-Fi.
2. Settings → OSC → VMC: enable, "port in" 39540.
3. Allow UDP 39540 and TCP 21110 through the firewall.
4. In the app: SlimeVR → enter the PC's IP (or Find servers) → Enable → Start tracking.
5. Do not use Full, Yaw or Mounting reset for these trackers. Turn off skating correction and floor clip.
6. Output: SteamVR through SlimeVR's driver; Quest standalone through Settings → OSC → VRChat
   with the headset's IP (https://docs.slimevr.dev/server/osc-information.html).
