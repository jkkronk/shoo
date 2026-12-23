# How Shoo decides

What the detector does with each camera frame, why, and how well it works. The code is in
`Shoo/Detection/`; everything except `VisionFrameAnalyzer` is pure logic with unit tests.

## From frame to reminder

1. **Vision** finds up to two hands. If there are none, the frame is done. Otherwise it finds the
   face too (`VisionFrameAnalyzer`).
2. **Targets:** the center of the lips, and the center of the lower nose (`FaceGeometry`).
3. **Score:** how close the nearest fingertip is to each target, measured in *face widths*
   (`ProximityAnalyzer`). It is 1 on the target and 0.5 at the *contact distance*, which the
   Sensitivity slider sets.
4. **Time:** the score is smoothed, and contact has to add up to the *dwell time* before it counts
   as a gesture (`GestureDetector`).
5. **Reminder:** a gesture shows a reminder right away, then at most one per cooldown
   (`AlertManager`).

| Sensitivity | Contact distance (face widths) | Dwell time |
|---|---|---|
| Lowest | 0.10 | 0.9 s |
| Middle (default) | 0.18 | 0.6 s |
| Highest | 0.26 | 0.3 s |

## Why it works this way

These come from looking at what Vision really reports for photos of people touching their faces:

- **Distances are in face widths.** Vision's face box is always square in pixels, so dividing by its
  size makes the result independent of how far away you sit and of the camera's shape. Distances
  relative to the frame, as before, made Shoo stricter for people who sit close to the camera and
  looser for those who sit far away.
- **Confidence is a gate, not a weight.** A finger at the mouth is partly hidden, so Vision is least
  sure of exactly the fingertips that matter (median confidence 0.5 to 0.6). Multiplying by
  confidence, as before, meant that one finger at the mouth usually couldn't reach the threshold.
- **Only the nearest fingertip counts.** Adding fingertips up let a hand holding a phone near the
  chin outscore one finger in the mouth.
- **The nose target leaves out the bridge.** Vision's `noseCrest` runs up between the eyes, so
  including it made adjusting glasses look like nose picking.
- **The last known face is kept for 1.5 s.** A hand at the mouth sometimes hides so much of the face
  that Vision loses it (4 of the 40 photos below).
- **Time is in seconds, not frames,** so Shoo reacts equally fast at the reduced frame rate of Low
  Power Mode. A dropped frame costs a moment instead of starting the count over.
- **Hands first, and fewer frames without one.** With no hand in view, Shoo looks at 5 frames a second
  instead of 12 and skips the face. By the per-request timings on a CI machine, that is about 80%
  less Vision work, most of the day.

## Measurements

373 crops of people from COCO train2017 photos, run through Vision on macOS 26 and then through the
old and the new Swift code. An AI assistant (Claude) looked at each photo and labeled it, before
seeing any detector output; no person has checked the labels. A photo counts as detected when a
single frame scores as contact.

- **Touches:** 40 photos of a bare hand at the mouth or nose. Shoo should react.
- **Others:** 255 photos of a hand near the face that isn't touching the mouth or nose: on the phone,
  resting on the cheek or chin, or in front of the face. Shoo shouldn't react.

| Sensitivity | Touches caught, before | after | False alarms, before | after |
|---|---|---|---|---|
| Lowest | 13 of 40 (32%) | 20 of 40 (50%) | 8 of 255 (3%) | 10 of 255 (4%) |
| 25% | 18 (45%) | 22 (55%) | 28 (11%) | 16 (6%) |
| **Middle (default)** | **22 (55%)** | **28 (70%)** | **58 (23%)** | **25 (10%)** |
| 75% | 27 (68%) | 30 (75%) | 96 (38%) | 48 (19%) |
| Highest | 29 (72%) | 32 (80%) | 140 (55%) | 71 (28%) |

How far to trust these numbers:

- The drop in false alarms at the default is solid: 13 percentage points, 95% interval 8 to 18. The
  gain in touches caught is likely but less certain, because there are only 40 of them: 15 points,
  95% interval −3 to 32.
- The contact distances were chosen on these same photos, so expect real results to be a little worse.
  In a random split into two halves, false alarms fall by more than half in both, but touches caught
  only go up in one of them (6 to 12 of 14); in the other they stay at 16 of 26.
- They are single photos taken by all kinds of cameras, not webcam video. The dwell time isn't
  measured here at all; it keeps the reaction time Shoo had before.
- Eating, drinking and brushing teeth look like touching: 26 of 78 such photos score as contact at the
  default (36 before).

Things that were tried and didn't help enough to keep: guessing hidden fingertips from the other
finger joints, using those joints directly, rejecting hands that look too large to be at the face,
separate rules for below the mouth, and averaging the nearest few fingertips.

## Changing it

Keep the numbers in `DetectorConfig` and this page in step. `DetectionMetricsTests` replays a
synthetic session (touches, dropouts, chin rests, glasses, passing hands) through the whole decision
path and fails if a touch is missed or an everyday movement sets it off. It guards against
regressions; it can't tell whether a new threshold is better. For that, measure on real images.
