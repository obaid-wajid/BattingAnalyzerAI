
import math
from statistics import mean


VISIBILITY_THRESHOLD = 0.5
MAX_BODY_DISTANCE_RATIO = 5.0
MAX_FOOT_MOVEMENT_RATIO = 2.0


def get_point(landmarks, name):
    for point in landmarks:
        if (
            point.get("name") == name
            and point.get("visibility", 0) >= VISIBILITY_THRESHOLD
        ):
            return point
    return None


def calculate_distance(a, b):
    if a is None or b is None:
        return None

    return math.hypot(
        a["x"] - b["x"],
        a["y"] - b["y"]
    )


def calculate_angle(a, b, c):
    if not all([a, b, c]):
        return None

    ba = (a["x"] - b["x"], a["y"] - b["y"])
    bc = (c["x"] - b["x"], c["y"] - b["y"])

    magnitude_ba = math.hypot(*ba)
    magnitude_bc = math.hypot(*bc)

    if magnitude_ba == 0 or magnitude_bc == 0:
        return None

    dot = ba[0] * bc[0] + ba[1] * bc[1]
    cosine = dot / (magnitude_ba * magnitude_bc)
    cosine = max(-1.0, min(1.0, cosine))

    return round(math.degrees(math.acos(cosine)), 2)


def calculate_line_tilt(left, right):
    if left is None or right is None:
        return None

    dx = right["x"] - left["x"]
    dy = right["y"] - left["y"]

    if dx == 0 and dy == 0:
        return None

    angle = math.degrees(math.atan2(dy, dx))

    # A body line has no forward or backward direction.
    # Normalize its angle to avoid wraparound errors.
    angle = ((angle + 90) % 180) - 90

    return round(angle, 2)


def summarize(values):
    values = [v for v in values if v is not None]

    if not values:
        return None

    return {
        "average": round(mean(values), 2),
        "minimum": round(min(values), 2),
        "maximum": round(max(values), 2)
    }


def validate_batting_video(pose_frames, sampled_frames):
    """
    Checks whether enough human pose data exists for analysis.

    This is a pose-quality check, NOT a cricket-shot classifier.
    """

    detected_frames = len(pose_frames)

    detection_ratio = (
        detected_frames / sampled_frames
        if sampled_frames > 0
        else 0
    )

    # Require at least 3 detected frames.
    if detected_frames < 3:
        return {
            "valid": False,
            "status": "insufficient_pose_data",
            "message": (
                "Not enough human body movement was detected. "
                "Please upload a clearer video showing a person."
            ),
            "detected_frames": detected_frames,
            "detection_ratio": round(detection_ratio, 2)
        }

    # Require at least 35% pose detection.
    if detection_ratio < 0.35:
        return {
            "valid": False,
            "status": "poor_pose_detection",
            "message": (
                "The person's body could not be detected consistently. "
                "Please upload a clearer, full-body video."
            ),
            "detected_frames": detected_frames,
            "detection_ratio": round(detection_ratio, 2)
        }

    return {
        "valid": True,
        "status": "pose_data_available",
        "message": (
            "Human movement data is available. "
            "Cricket batting activity has not yet been verified."
        ),
        "detected_frames": detected_frames,
        "detection_ratio": round(detection_ratio, 2),
        "cricket_verified": False
    }

def analyze_movement(pose_frames):
    measurements = {
        "shoulder_line_tilt": [],
        "hip_line_tilt": [],
        "left_knee_angle": [],
        "right_knee_angle": [],
        "head_offset": [],
        "left_wrist_distance": [],
        "right_wrist_distance": []
    }

    ankle_positions = {
        "left": [],
        "right": []
    }

    for frame_index, frame in enumerate(pose_frames):
        landmarks = frame.get("landmarks", [])

        nose = get_point(landmarks, "nose")

        left_shoulder = get_point(landmarks, "left_shoulder")
        right_shoulder = get_point(landmarks, "right_shoulder")

        left_hip = get_point(landmarks, "left_hip")
        right_hip = get_point(landmarks, "right_hip")

        left_wrist = get_point(landmarks, "left_wrist")
        right_wrist = get_point(landmarks, "right_wrist")

        left_knee = get_point(landmarks, "left_knee")
        right_knee = get_point(landmarks, "right_knee")

        left_ankle = get_point(landmarks, "left_ankle")
        right_ankle = get_point(landmarks, "right_ankle")

        shoulder_width = calculate_distance(
            left_shoulder, right_shoulder
        )

        if shoulder_width is not None and shoulder_width <= 0:
            shoulder_width = None

        # Shoulder and hip line angles.
        shoulder_tilt = calculate_line_tilt(
            left_shoulder, right_shoulder
        )

        hip_tilt = calculate_line_tilt(
            left_hip, right_hip
        )

        if shoulder_tilt is not None:
            measurements["shoulder_line_tilt"].append(shoulder_tilt)

        if hip_tilt is not None:
            measurements["hip_line_tilt"].append(hip_tilt)

        # Knee angles.
        measurements["left_knee_angle"].append(
            calculate_angle(left_hip, left_knee, left_ankle)
        )

        measurements["right_knee_angle"].append(
            calculate_angle(right_hip, right_knee, right_ankle)
        )

        # Head position relative to shoulder midpoint.
        if nose and shoulder_width:
            midpoint = {
                "x": (left_shoulder["x"] + right_shoulder["x"]) / 2,
                "y": (left_shoulder["y"] + right_shoulder["y"]) / 2
            }

            distance = calculate_distance(nose, midpoint)
            ratio = distance / shoulder_width

            if ratio <= MAX_BODY_DISTANCE_RATIO:
                measurements["head_offset"].append(round(ratio, 3))

        # Wrist distance relative to shoulder width.
        if shoulder_width:
            wrist_data = [
                ("left_wrist_distance", left_wrist, left_shoulder),
                ("right_wrist_distance", right_wrist, right_shoulder)
            ]

            for key, wrist, shoulder in wrist_data:
                distance = calculate_distance(wrist, shoulder)

                if distance is not None:
                    ratio = distance / shoulder_width

                    if ratio <= MAX_BODY_DISTANCE_RATIO:
                        measurements[key].append(round(ratio, 3))

        # Save ankle positions with frame number and shoulder width.
        if shoulder_width:
            if left_ankle:
                ankle_positions["left"].append(
                    (frame_index, left_ankle, shoulder_width)
                )

            if right_ankle:
                ankle_positions["right"].append(
                    (frame_index, right_ankle, shoulder_width)
                )

    # Calculate normalized foot movement.
    foot_movement = {}

    for side, positions in ankle_positions.items():
        total_movement = 0
        valid_segments = 0
        skipped_segments = 0

        for previous, current in zip(positions, positions[1:]):
            previous_index, previous_point, previous_width = previous
            current_index, current_point, current_width = current

            # Do not connect measurements across missing frames.
            if current_index - previous_index != 1:
                skipped_segments += 1
                continue

            distance = calculate_distance(
                previous_point, current_point
            )

            average_width = (previous_width + current_width) / 2
            movement_ratio = distance / average_width

            # Ignore unusually large tracking jumps.
            if movement_ratio > MAX_FOOT_MOVEMENT_RATIO:
                skipped_segments += 1
                continue

            total_movement += movement_ratio
            valid_segments += 1

        foot_movement[side] = {
            "total_shoulder_widths": round(total_movement, 3),
            "valid_segments": valid_segments,
            "skipped_segments": skipped_segments
        }

    return {
        "frames_analyzed": len(pose_frames),
        "measurements": {
            key: summarize(values)
            for key, values in measurements.items()
        },
        "foot_movement": foot_movement,
        "note": (
            "Measurements are approximate 2D pose estimates. "
            "They are not confirmed cricket technique scores. "
            "Unusually large tracking jumps are excluded."
        )
    }
