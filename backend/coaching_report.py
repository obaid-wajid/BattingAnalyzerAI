import math


_METRICS = (
    ("shoulder_line_tilt", "Shoulder alignment", "degrees", "upper"),
    ("hip_line_tilt", "Hip alignment", "degrees", "upper"),
    ("left_knee_angle", "Left knee angle", "degrees", "lower"),
    ("right_knee_angle", "Right knee angle", "degrees", "lower"),
    ("head_offset", "Head offset", "shoulder-widths", "upper"),
    ("left_wrist_distance", "Left wrist reach", "shoulder-widths", "upper"),
    ("right_wrist_distance", "Right wrist reach", "shoulder-widths", "upper"),
)


def _is_finite_number(value):
    return (
        isinstance(value, (int, float))
        and not isinstance(value, bool)
        and math.isfinite(value)
    )


def build_coaching_report(movement_analysis, pose_validation):
    measurements = movement_analysis.get("measurements", {})
    observations = []
    unavailable = []
    available_groups = {"upper": [], "lower": []}

    for key, label, unit, group in _METRICS:
        summary = measurements.get(key) if isinstance(measurements, dict) else None
        if not isinstance(summary, dict) or not all(
            _is_finite_number(summary.get(field))
            for field in ("average", "minimum", "maximum")
        ):
            unavailable.append(label)
            continue

        count = summary.get("count")
        sample_text = (
            f" across {count} measured frames"
            if isinstance(count, int) and count > 0
            else ""
        )
        observations.append(
            f"{label}: average {summary['average']:.2f} {unit}; "
            f"range {summary['minimum']:.2f} to "
            f"{summary['maximum']:.2f} {unit}{sample_text}."
        )
        available_groups[group].append(label)

    foot_movement = movement_analysis.get("foot_movement", {})
    if isinstance(foot_movement, dict):
        for side in ("left", "right"):
            movement = foot_movement.get(side)
            if not isinstance(movement, dict):
                continue
            total = movement.get("total_shoulder_widths")
            segments = movement.get("valid_segments")
            if _is_finite_number(total) and isinstance(segments, int) and segments:
                observations.append(
                    f"{side.title()} foot movement: {total:.3f} "
                    f"shoulder-widths across {segments} valid adjacent "
                    "sample segments."
                )
                available_groups["lower"].append(f"{side.title()} foot movement")

    recommendations = []
    practice_drills = []
    if available_groups["upper"]:
        upper_metrics = ", ".join(available_groups["upper"])
        recommendations.append(
            f"Review the measured {upper_metrics} during slow shadow batting "
            "with a qualified coach. These camera-dependent 2D values have "
            "no validated ideal range."
        )
        practice_drills.append(
            f"Controlled shadow batting: film the set-up, swing, and finish "
            f"with the full body visible, then review {upper_metrics} with a "
            "coach."
        )

    if available_groups["lower"]:
        lower_metrics = ", ".join(available_groups["lower"])
        recommendations.append(
            f"Review the measured {lower_metrics} during a filmed "
            "stance-to-step sequence; the measurements are not technique "
            "grades."
        )
        practice_drills.append(
            "Stance-and-step shadow batting: film a slow set-up and forward "
            f"step with the full body visible, then review {lower_metrics} "
            "with a coach."
        )

    limitations = [
        "Pose values are approximate 2D estimates and depend on camera "
        "angle, visibility, and tracking quality.",
        "No validated batting reference ranges are configured, so "
        "measurements alone are not used to assert a batting strength or "
        "technique fault.",
    ]
    if unavailable:
        limitations.append(
            "Measurements unavailable: " + ", ".join(unavailable) + "."
        )
    if not observations:
        limitations.append(
            "No measurement-supported coaching recommendation or drill "
            "could be generated for this video."
        )

    return {
        "observations": observations,
        "strengths": [],
        "areas_for_improvement": [],
        "recommendations": recommendations,
        "practice_drills": practice_drills,
        "limitations": limitations,
        "pose_coverage": {
            "detected_frames": pose_validation.get("detected_frames"),
            "sampled_frames": pose_validation.get("sampled_frames"),
            "detection_ratio": pose_validation.get("detection_ratio"),
        },
    }
