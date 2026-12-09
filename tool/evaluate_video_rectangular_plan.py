"""Offline planning experiment. Does not change capture or certify continuous coverage.

Uses calibrated rectangular frustum half spaces, erosion by orientation uncertainty,
actual sensor rotation, bounded device roll, and the existing four-degree heading bins.
"""
import argparse
import json
import math


def coverage(calibration, pitches, sensor_orientation, margin=4.0, roll_bound=4.0):
    h = math.tan(math.radians(calibration['horizontalFov'] / 2))
    v = math.tan(math.radians(calibration['verticalFov'] / 2))
    erosion = math.sin(math.radians(margin))
    covered = total = 0.0
    missing = []
    # Worst bin phase and roll samples; erosion accounts for arbitrary small
    # orientation perturbations, separately from the bounded nominal roll.
    for elevation in range(-90, 91):
        worst = True
        for phase in (0, 1, 2):
            for roll in (-roll_bound, 0, roll_bound):
                valid = False
                angle = math.radians(sensor_orientation + roll)
                for pitch in pitches:
                    p = math.radians(pitch)
                    e = math.radians(elevation)
                    for offset in range(-6, 7):
                        delta = math.radians(phase + 4 * offset)
                        depth = math.cos(e) * math.cos(p) * math.cos(delta) + math.sin(e) * math.sin(p)
                        x = math.cos(e) * math.sin(delta)
                        y = -math.cos(e) * math.sin(p) * math.cos(delta) + math.sin(e) * math.cos(p)
                        sx = math.cos(angle) * x - math.sin(angle) * y
                        sy = math.sin(angle) * x + math.cos(angle) * y
                        if (depth > 0 and (h * depth - abs(sx)) / math.sqrt(1 + h*h) >= erosion
                                and (v * depth - abs(sy)) / math.sqrt(1 + v*v) >= erosion):
                            valid = True
                            break
                    if valid:
                        break
                if not valid:
                    worst = False
        weight = math.cos(math.radians(elevation))
        total += weight
        covered += weight * worst
        if not worst:
            missing.append(elevation)
    return {'pitches': pitches, 'sampledAreaPercent': 100 * covered / total,
            'uncoveredElevationsIncludingPoles': missing,
            'orientationMarginDegrees': margin, 'testedRollBoundDegrees': roll_bound}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('calibration')
    parser.add_argument('--sensor-orientation', type=int, default=90)
    parser.add_argument('--orientation-margin', type=float, default=4.0)
    parser.add_argument('--roll-bound', type=float, default=4.0)
    args = parser.parse_args()
    if not 0 <= args.orientation_margin < 45 or not 0 <= args.roll_bound <= 90:
        parser.error('Margin must be in [0,45) and roll bound in [0,90].')
    calibration = json.load(open(args.calibration))['videoCalibration']
    print(json.dumps({'method': 'rectangular_half_spaces_eroded_spherical_sampling',
                      'limitation': 'Sampled geometry only; requires continuous proof and bounded roll capture guidance before adoption.',
                      'plans': [coverage(calibration, p, args.sensor_orientation, args.orientation_margin, args.roll_bound) for p in
                                ([0, 47.5, -47.5], [0, 30, 60, -30, -60],
                                 [0, 23.74234, 47.48468, 71.22702, -23.74234, -47.48468, -71.22702])]}, indent=2))


if __name__ == '__main__':
    main()
