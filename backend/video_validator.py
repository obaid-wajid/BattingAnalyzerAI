import hashlib
import json
import logging
import math
import os
from functools import lru_cache
from pathlib import Path

import cv2
import joblib
import pandas as pd

from ml.feature_extractor import extract_features
from pose_detector import PoseDetector


BASE_DIR = os.path.dirname(os.path.abspath(__file__))
ML_DIR = os.path.join(BASE_DIR, "ml")
ACTIVITY_MODEL_PATH = os.path.join(
    ML_DIR, "models", "activity_classifier.pkl"
)

SUPPORTED_VIDEO_EXTENSIONS = {
    ".3gp",
    ".avi",
    ".m4v",
    ".mkv",
    ".mov",
    ".mp4",
    ".webm",
}
MAX_VIDEO_DURATION_SECONDS = 120
VALIDATION_SAMPLE_RATE = 5
MAX_VALIDATION_SAMPLES = 600
MIN_FEATURE_FRAMES = 3
MIN_CRICKET_MEAN_PROBABILITY = 0.80
MIN_HIGH_CONFIDENCE_FRAME_RATIO = 0.60
HIGH_CONFIDENCE_FRAME_PROBABILITY = 0.80

logger = logging.getLogger(__name__)


def load_hashes(filename):
    path = os.path.join(ML_DIR, filename)

    if not os.path.exists(path):
        raise FileNotFoundError(f"Fingerprint database missing: {filename}")

    with open(path, "r", encoding="utf-8") as file:
        hashes = json.load(file)

    if not isinstance(hashes, dict):
        raise ValueError(f"Fingerprint database is invalid: {filename}")

    return hashes


def calculate_sha256(file_path):
    sha256 = hashlib.sha256()

    with open(file_path, "rb") as file:
        for chunk in iter(lambda: file.read(1024 * 1024), b""):
            sha256.update(chunk)

    return sha256.hexdigest()


def check_readable_video(file_path):
    cap = cv2.VideoCapture(file_path)

    try:
        if not cap.isOpened():
            return False

        success, frame = cap.read()
        return success and frame is not None and frame.size > 0
    finally:
        cap.release()


def get_video_metadata(cap):
    orientation = None
    orientation_auto = None

    if hasattr(cv2, "CAP_PROP_ORIENTATION_META"):
        orientation = cap.get(cv2.CAP_PROP_ORIENTATION_META)
    if hasattr(cv2, "CAP_PROP_ORIENTATION_AUTO"):
        orientation_auto = cap.get(cv2.CAP_PROP_ORIENTATION_AUTO)

    return {
        "fps": cap.get(cv2.CAP_PROP_FPS),
        "total_frames": cap.get(cv2.CAP_PROP_FRAME_COUNT),
        "width": cap.get(cv2.CAP_PROP_FRAME_WIDTH),
        "height": cap.get(cv2.CAP_PROP_FRAME_HEIGHT),
        "orientation_metadata": orientation,
        "orientation_auto": orientation_auto,
    }


def build_video_sample_indices(total_frames, fps):
    if total_frames <= 0 or not math.isfinite(fps) or fps <= 0:
        return []

    frame_interval = max(1, round(fps / VALIDATION_SAMPLE_RATE))
    if math.ceil(total_frames / frame_interval) > MAX_VALIDATION_SAMPLES:
        frame_interval = math.ceil(total_frames / MAX_VALIDATION_SAMPLES)

    frame_indices = list(range(0, total_frames, frame_interval))
    if frame_indices[-1] != total_frames - 1:
        frame_indices.append(total_frames - 1)

    return frame_indices


@lru_cache(maxsize=1)
def _load_activity_classifier():
    if not os.path.isfile(ACTIVITY_MODEL_PATH):
        raise FileNotFoundError(
            "The trained cricket activity classifier is missing."
        )

    artifact = joblib.load(ACTIVITY_MODEL_PATH)
    if not isinstance(artifact, dict):
        raise ValueError("The trained activity classifier has an invalid format.")

    model = artifact.get("model")
    feature_names = artifact.get("features")
    try:
        classes = list(model.classes_)
    except (AttributeError, TypeError):
        classes = []

    if (
        not callable(getattr(model, "predict_proba", None))
        or not isinstance(feature_names, list)
        or not feature_names
        or "cricket" not in classes
    ):
        raise ValueError("The trained activity classifier is not usable.")

    return model, feature_names, classes


def _invalid(reason, message, **details):
    return {
        "valid": False,
        "cricket_verified": False,
        "reason": reason,
        "message": message,
        **details,
    }


def _find_hash_match(filename, uploaded_hash):
    try:
        hashes = load_hashes(filename)
    except (FileNotFoundError, OSError, json.JSONDecodeError, ValueError) as error:
        logger.warning("Cannot use %s: %s", filename, error)
        return None

    for saved_name, saved_hash in hashes.items():
        if isinstance(saved_hash, str) and uploaded_hash == saved_hash.lower():
            return saved_name

    return None


def _classification_summary(probabilities):
    if len(probabilities) < MIN_FEATURE_FRAMES:
        return {
            "valid": False,
            "reason": "insufficient_activity_samples",
            "message": (
                "Not enough recognizable full-body frames were found to verify "
                "a batting action. Use a clear video showing the batter."
            ),
            "mean_probability": None,
            "high_confidence_ratio": None,
        }

    mean_probability = sum(probabilities) / len(probabilities)
    high_confidence_ratio = sum(
        probability >= HIGH_CONFIDENCE_FRAME_PROBABILITY
        for probability in probabilities
    ) / len(probabilities)

    is_cricket_batting = (
        mean_probability >= MIN_CRICKET_MEAN_PROBABILITY
        and high_confidence_ratio >= MIN_HIGH_CONFIDENCE_FRAME_RATIO
    )

    if is_cricket_batting:
        return {
            "valid": True,
            "reason": "batting_activity_detected",
            "message": (
                "The video passed the conservative cricket-batting activity "
                "checks."
            ),
            "mean_probability": round(mean_probability, 3),
            "high_confidence_ratio": round(high_confidence_ratio, 3),
        }

    return {
        "valid": False,
        "reason": "non_cricket_or_uncertain",
        "message": (
            "Cricket batting activity could not be verified with enough "
            "confidence. Upload a clear video showing a complete batting "
            "action."
        ),
        "mean_probability": round(mean_probability, 3),
        "high_confidence_ratio": round(high_confidence_ratio, 3),
    }


def validate_uploaded_video(file_path):
    path = Path(file_path)
    extension = path.suffix.lower()

    if extension not in SUPPORTED_VIDEO_EXTENSIONS:
        return _invalid(
            "unsupported_format",
            "This video format is not supported. Choose an MP4, MOV, M4V, AVI, "
            "MKV, WEBM, or 3GP video.",
        )

    try:
        file_size = path.stat().st_size
    except OSError:
        return _invalid(
            "invalid_video",
            "The selected video file could not be read.",
        )

    if file_size == 0:
        return _invalid("invalid_video", "The selected video file is empty.")

    cap = cv2.VideoCapture(os.fspath(path))
    if not cap.isOpened():
        cap.release()
        return _invalid(
            "invalid_video",
            "The video could not be decoded. Choose a valid supported video.",
        )

    metadata = get_video_metadata(cap)
    fps = metadata["fps"]
    reported_frames = metadata["total_frames"]

    if (
        not math.isfinite(fps)
        or fps <= 0
        or not math.isfinite(reported_frames)
        or reported_frames <= 0
    ):
        cap.release()
        return _invalid(
            "invalid_video",
            "The video has invalid or unreadable frame information.",
        )

    total_frames = int(reported_frames)
    duration = total_frames / fps
    if not math.isfinite(duration) or duration <= 0:
        cap.release()
        return _invalid(
            "invalid_video",
            "The video duration could not be determined.",
        )

    if duration > MAX_VIDEO_DURATION_SECONDS:
        cap.release()
        return _invalid(
            "video_too_long",
            "Video must not exceed 2 minutes.",
            duration_seconds=round(duration, 2),
        )

    logger.info(
        "Video validation metadata: bytes=%d fps=%.3f frames=%d "
        "duration_seconds=%.3f dimensions=%dx%d orientation_metadata=%s "
        "orientation_auto=%s",
        file_size,
        fps,
        total_frames,
        duration,
        round(metadata["width"]),
        round(metadata["height"]),
        metadata["orientation_metadata"],
        metadata["orientation_auto"],
    )

    try:
        uploaded_hash = calculate_sha256(path)
    except OSError:
        cap.release()
        return _invalid(
            "invalid_video",
            "The selected video file could not be read.",
        )

    known_non_cricket = _find_hash_match(
        "non_cricket_hashes.json",
        uploaded_hash,
    )
    if known_non_cricket is not None:
        cap.release()
        return _invalid(
            "known_non_cricket",
            "This video matches a known non-cricket recording.",
            matched_video=known_non_cricket,
            duration_seconds=round(duration, 2),
        )

    registered_cricket_video = _find_hash_match(
        "cricket_hashes.json",
        uploaded_hash,
    )

    try:
        model, feature_names, classes = _load_activity_classifier()
        detector = PoseDetector()
    except Exception as error:
        cap.release()
        logger.exception("Cricket activity validation is unavailable")
        return _invalid(
            "validation_unavailable",
            "Cricket video validation is unavailable. The video was not "
            "uploaded; try again after the validation service is restored.",
        )

    frame_indices = build_video_sample_indices(total_frames, fps)
    logger.info(
        "Video validation sampling: samples=%d first_indices=%s "
        "last_indices=%s",
        len(frame_indices),
        frame_indices[:5],
        frame_indices[-5:],
    )

    decoded_frames = 0
    pose_detected_frames = 0
    feature_rows = []
    decode_failures = []

    try:
        for frame_index in frame_indices:
            if not cap.set(cv2.CAP_PROP_POS_FRAMES, frame_index):
                decode_failures.append((frame_index, "seek"))
                logger.warning(
                    "Video validation could not seek to sampled frame %d",
                    frame_index,
                )
                continue

            success, frame = cap.read()
            if not success or frame is None or frame.size == 0:
                decode_failures.append((frame_index, "read"))
                logger.warning(
                    "Video validation could not decode sampled frame %d",
                    frame_index,
                )
                continue

            decoded_frames += 1
            timestamp_ms = round(frame_index / fps * 1000)
            pose_result = detector.detect_pose(frame, timestamp_ms)

            if not pose_result.get("detected"):
                continue

            pose_detected_frames += 1
            features = extract_features(pose_result.get("landmarks", []))
            if features is None:
                continue

            try:
                feature_row = [float(features[name]) for name in feature_names]
            except (KeyError, TypeError, ValueError):
                continue

            if all(math.isfinite(value) for value in feature_row):
                feature_rows.append(feature_row)
    except Exception as error:
        logger.exception("Video frame validation failed")
        return _invalid(
            "validation_unavailable",
            "Cricket video validation could not process this video. The video "
            "was not uploaded; try again later.",
        )
    finally:
        detector.close()
        cap.release()

    decode_ratio = decoded_frames / len(frame_indices)
    if (
        decoded_frames < 3
        or decode_ratio < 0.8
        or decode_failures
    ):
        logger.warning(
            "Video validation decode incomplete: decoded=%d requested=%d "
            "failures=%s",
            decoded_frames,
            len(frame_indices),
            decode_failures[:10],
        )
        return _invalid(
            "corrupted_or_unsupported_video",
            "The video could not be decoded consistently. It may be damaged "
            "or use an unsupported codec.",
            duration_seconds=round(duration, 2),
            sampled_frames=len(frame_indices),
            decoded_frames=decoded_frames,
        )

    if len(feature_rows) < MIN_FEATURE_FRAMES:
        return _invalid(
            "insufficient_pose_data",
            "Not enough clear full-body movement was detected to verify "
            "cricket batting. Use a well-lit video that shows the batter.",
            duration_seconds=round(duration, 2),
            sampled_frames=len(frame_indices),
            decoded_frames=decoded_frames,
            pose_detected_frames=pose_detected_frames,
            feature_frames=len(feature_rows),
        )

    try:
        cricket_index = classes.index("cricket")
        probability_matrix = model.predict_proba(
            pd.DataFrame(feature_rows, columns=feature_names)
        )
        probabilities = [
            float(row[cricket_index])
            for row in probability_matrix
        ]
    except Exception as error:
        logger.exception("Cricket activity classifier failed")
        return _invalid(
            "validation_unavailable",
            "Cricket video validation could not classify this video. The "
            "video was not uploaded; try again later.",
        )

    classification = _classification_summary(probabilities)
    details = {
        "duration_seconds": round(duration, 2),
        "fps": round(fps, 2),
        "total_frames": total_frames,
        "sampled_frames": len(frame_indices),
        "decoded_frames": decoded_frames,
        "pose_detected_frames": pose_detected_frames,
        "feature_frames": len(feature_rows),
        "mean_cricket_probability": classification["mean_probability"],
        "high_confidence_frame_ratio": classification["high_confidence_ratio"],
        "registered_cricket_reference": registered_cricket_video,
        "cricket_verified": classification["valid"],
    }

    return {
        **classification,
        **details,
    }
