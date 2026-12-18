import asyncio
import io
import tempfile
import unittest
from pathlib import Path
from unittest.mock import AsyncMock, patch

import cv2
import numpy as np

import coaching_report
import main
import movement_analyzer
import pose_detector
import video_validator


FEATURE_NAMES = [
    "shoulder_tilt",
    "hip_tilt",
    "left_knee_angle",
    "right_knee_angle",
    "left_elbow_angle",
    "right_elbow_angle",
    "left_wrist_distance",
    "right_wrist_distance",
    "head_offset",
]


class _FakeCapture:
    def __init__(
        self,
        _path,
        *,
        fps=5,
        frame_count=25,
        fail_read_frames=(),
    ):
        self.fps = fps
        self.frame_count = frame_count
        self.fail_read_frames = set(fail_read_frames)
        self.requested_frames = []
        self.current_frame = None

    def isOpened(self):
        return True

    def get(self, prop):
        if prop == cv2.CAP_PROP_FPS:
            return self.fps
        if prop == cv2.CAP_PROP_FRAME_COUNT:
            return self.frame_count
        return 0

    def set(self, _prop, frame_index):
        self.requested_frames.append(frame_index)
        self.current_frame = frame_index
        return True

    def read(self):
        if self.current_frame in self.fail_read_frames:
            return False, None
        return True, np.zeros((2, 2, 3), dtype=np.uint8)

    def release(self):
        pass


class _FakeDetector:
    def detect_pose(self, _frame, _timestamp_ms):
        return {"detected": True, "landmarks": []}

    def close(self):
        pass


class _FakeClassifier:
    classes_ = np.array(["cricket", "non_cricket"])

    def __init__(self, cricket_probability):
        self.cricket_probability = cricket_probability

    def predict_proba(self, rows):
        return [
            [self.cricket_probability, 1 - self.cricket_probability]
            for _ in rows
        ]


def _features(_landmarks):
    return {
        "shoulder_tilt": 0.0,
        "hip_tilt": 0.0,
        "left_knee_angle": 100.0,
        "right_knee_angle": 100.0,
        "left_elbow_angle": 90.0,
        "right_elbow_angle": 90.0,
        "left_wrist_distance": 1.0,
        "right_wrist_distance": 1.0,
        "head_offset": 0.5,
    }


def _pose_landmarks(shoulder_y_offset=10, ankle_x_offset=0):
    points = {
        "nose": (150, 50),
        "left_shoulder": (100, 100),
        "right_shoulder": (200, 100 + shoulder_y_offset),
        "left_hip": (115, 200),
        "right_hip": (185, 205),
        "left_wrist": (80, 160),
        "right_wrist": (220, 160),
        "left_knee": (115, 300),
        "right_knee": (185, 300),
        "left_ankle": (100 + ankle_x_offset, 400),
        "right_ankle": (200 + ankle_x_offset, 400),
    }
    return [
        {
            "name": name,
            "x": x,
            "y": y,
            "visibility": 0.9,
        }
        for name, (x, y) in points.items()
    ]


class VideoValidatorTests(unittest.TestCase):
    def _create_video_file(self, directory, name="fixture.mp4", content=b"bytes"):
        path = Path(directory) / name
        path.write_bytes(content)
        return path

    def test_video_sample_indices_use_five_hz_and_include_final_frame(self):
        indices = video_validator.build_video_sample_indices(
            total_frames=150,
            fps=30,
        )

        self.assertEqual(indices, [*range(0, 150, 6), 149])
        self.assertEqual(indices[-1], 149)

    def test_coaching_report_uses_measurements_and_marks_missing_metrics(self):
        report = coaching_report.build_coaching_report(
            {
                "measurements": {
                    "shoulder_line_tilt": {
                        "average": 2.5,
                        "minimum": 1.0,
                        "maximum": 4.0,
                        "count": 3,
                    },
                    "left_knee_angle": None,
                },
                "foot_movement": {},
            },
            {
                "detected_frames": 3,
                "sampled_frames": 12,
                "detection_ratio": 0.25,
            },
        )

        self.assertIn(
            "Shoulder alignment: average 2.50 degrees; range 1.00 to "
            "4.00 degrees across 3 measured frames.",
            report["observations"],
        )
        self.assertEqual(report["strengths"], [])
        self.assertEqual(report["areas_for_improvement"], [])
        self.assertTrue(report["recommendations"])
        self.assertTrue(report["practice_drills"])
        self.assertTrue(
            any("Left knee angle" in item for item in report["limitations"])
        )
        self.assertEqual(
            report["pose_coverage"],
            {
                "detected_frames": 3,
                "sampled_frames": 12,
                "detection_ratio": 0.25,
            },
        )

    def test_coaching_report_has_no_observations_without_measurements(self):
        report = coaching_report.build_coaching_report(
            {
                "measurements": {"shoulder_line_tilt": None},
                "foot_movement": {},
            },
            {
                "detected_frames": 3,
                "sampled_frames": 12,
                "detection_ratio": 0.25,
            },
        )

        self.assertEqual(report["observations"], [])
        self.assertEqual(report["recommendations"], [])
        self.assertEqual(report["practice_drills"], [])
        self.assertTrue(
            any("coaching recommendation" in item for item in report["limitations"])
        )

    def test_pose_quality_accepts_three_detected_frames_below_old_ratio(self):
        result = movement_analyzer.validate_batting_video(
            [{"landmarks": []}] * 3,
            sampled_frames=12,
        )

        self.assertTrue(result["valid"])
        self.assertEqual(result["detected_frames"], 3)
        self.assertEqual(result["detection_ratio"], 0.25)

    def test_pose_quality_still_requires_three_detected_frames(self):
        result = movement_analyzer.validate_batting_video(
            [{"landmarks": []}] * 2,
            sampled_frames=12,
        )

        self.assertFalse(result["valid"])
        self.assertEqual(result["detected_frames"], 2)

    def test_foot_movement_does_not_bridge_missing_sample_slots(self):
        result = movement_analyzer.analyze_movement(
            [
                {
                    "sample_index": 0,
                    "landmarks": _pose_landmarks(ankle_x_offset=0),
                },
                {
                    "sample_index": 2,
                    "landmarks": _pose_landmarks(ankle_x_offset=10),
                },
            ]
        )

        self.assertEqual(
            result["foot_movement"]["left"]["valid_segments"],
            0,
        )
        self.assertEqual(
            result["foot_movement"]["left"]["skipped_segments"],
            1,
        )

    def test_pose_detector_converts_bgr_frame_to_rgb_without_resizing(self):
        image = object()

        class FakeLandmarker:
            def __init__(self):
                self.image = None
                self.timestamp_ms = None

            def detect_for_video(self, input_image, timestamp_ms):
                self.image = input_image
                self.timestamp_ms = timestamp_ms

                class Result:
                    pose_landmarks = []

                return Result()

        detector = pose_detector.PoseDetector.__new__(
            pose_detector.PoseDetector
        )
        detector.landmarker = FakeLandmarker()
        detector.last_timestamp_ms = -1
        detector._logged_input = True
        frame = np.array([[[10, 20, 30]]], dtype=np.uint8)

        with patch.object(
            pose_detector.mp,
            "Image",
            return_value=image,
        ) as image_factory:
            result = detector.detect_pose(frame, 0)

        image_factory.assert_called_once()
        self.assertEqual(
            image_factory.call_args.kwargs["image_format"],
            pose_detector.mp.ImageFormat.SRGB,
        )
        np.testing.assert_array_equal(
            image_factory.call_args.kwargs["data"],
            np.array([[[30, 20, 10]]], dtype=np.uint8),
        )
        self.assertEqual(
            image_factory.call_args.kwargs["data"].shape,
            frame.shape,
        )
        self.assertIs(detector.landmarker.image, image)
        self.assertEqual(detector.landmarker.timestamp_ms, 0)
        self.assertFalse(result["detected"])

    def test_accepts_unregistered_video_with_consistent_classifier_scores(self):
        with tempfile.TemporaryDirectory() as directory:
            path = self._create_video_file(directory, "unregistered.mp4")

            captures = []

            def create_capture(video_path):
                capture = _FakeCapture(
                    video_path,
                    fps=30,
                    frame_count=150,
                )
                captures.append(capture)
                return capture

            with (
                patch.object(
                    video_validator.cv2,
                    "VideoCapture",
                    side_effect=create_capture,
                ),
                patch.object(
                    video_validator,
                    "_load_activity_classifier",
                    return_value=(
                        _FakeClassifier(0.95),
                        FEATURE_NAMES,
                        ["cricket", "non_cricket"],
                    ),
                ),
                patch.object(video_validator, "PoseDetector", _FakeDetector),
                patch.object(video_validator, "extract_features", _features),
                patch.object(video_validator, "_find_hash_match", return_value=None),
            ):
                result = video_validator.validate_uploaded_video(path)

        self.assertTrue(result["valid"])
        self.assertEqual(result["reason"], "batting_activity_detected")
        self.assertIsNone(result["registered_cricket_reference"])
        self.assertEqual(
            captures[0].requested_frames,
            video_validator.build_video_sample_indices(150, 30),
        )
        self.assertGreaterEqual(
            result["feature_frames"],
            video_validator.MIN_FEATURE_FRAMES,
        )

    def test_registered_hash_does_not_override_uncertain_classifier(self):
        with tempfile.TemporaryDirectory() as directory:
            path = self._create_video_file(directory, "registered.mp4")

            def hash_match(name, _digest):
                return "registered.mp4" if name == "cricket_hashes.json" else None

            with (
                patch.object(
                    video_validator.cv2,
                    "VideoCapture",
                    side_effect=lambda path: _FakeCapture(path),
                ),
                patch.object(
                    video_validator,
                    "_load_activity_classifier",
                    return_value=(
                        _FakeClassifier(0.65),
                        FEATURE_NAMES,
                        ["cricket", "non_cricket"],
                    ),
                ),
                patch.object(video_validator, "PoseDetector", _FakeDetector),
                patch.object(video_validator, "extract_features", _features),
                patch.object(
                    video_validator,
                    "_find_hash_match",
                    side_effect=hash_match,
                ),
            ):
                result = video_validator.validate_uploaded_video(path)

        self.assertFalse(result["valid"])
        self.assertEqual(result["reason"], "non_cricket_or_uncertain")
        self.assertEqual(
            result["registered_cricket_reference"],
            "registered.mp4",
        )

    def test_rejects_uncertain_activity_classifier_scores(self):
        result = video_validator._classification_summary([0.65, 0.75, 0.7])

        self.assertFalse(result["valid"])
        self.assertEqual(result["reason"], "non_cricket_or_uncertain")

    def test_rejects_unsupported_extension(self):
        with tempfile.TemporaryDirectory() as directory:
            path = self._create_video_file(directory, "recording.txt")

            result = video_validator.validate_uploaded_video(path)

        self.assertFalse(result["valid"])
        self.assertEqual(result["reason"], "unsupported_format")

    def test_rejects_corrupted_video(self):
        with tempfile.TemporaryDirectory() as directory:
            path = self._create_video_file(
                directory,
                "corrupted.mp4",
                b"not a video container",
            )

            result = video_validator.validate_uploaded_video(path)

        self.assertFalse(result["valid"])
        self.assertEqual(result["reason"], "invalid_video")

    def test_rejects_video_over_two_minutes(self):
        with tempfile.TemporaryDirectory() as directory:
            path = self._create_video_file(directory, "too_long.mp4")
            with (
                patch.object(
                    video_validator.cv2,
                    "VideoCapture",
                    side_effect=lambda path: _FakeCapture(
                        path,
                        fps=1,
                        frame_count=121,
                    ),
                ),
            ):
                result = video_validator.validate_uploaded_video(path)

        self.assertFalse(result["valid"])
        self.assertEqual(result["reason"], "video_too_long")


class VideoValidationEndpointTests(unittest.TestCase):
    def test_validation_endpoint_returns_backend_result(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "uploaded.mp4"
            path.write_bytes(b"uploaded file")
            validation = {
                "valid": True,
                "cricket_verified": True,
                "reason": "batting_activity_detected",
                "message": "Cricket batting activity was detected.",
            }
            upload = main.UploadFile(
                filename="uploaded.mp4",
                file=io.BytesIO(b"uploaded file"),
            )

            with (
                patch.object(
                    main,
                    "_store_upload",
                    new=AsyncMock(return_value=str(path)),
                ),
                patch.object(
                    main,
                    "validate_uploaded_video",
                    return_value=validation,
                ),
            ):
                response = asyncio.run(main.validate_video(upload))

        self.assertEqual(response["status"], "accepted")
        self.assertEqual(response["validation"], validation)
        self.assertEqual(
            response["message"],
            "Cricket batting activity was detected.",
        )
        self.assertFalse(path.exists())

    def test_analysis_endpoint_revalidates_video_and_rejects_it(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "uploaded.mp4"
            path.write_bytes(b"uploaded file")
            rejection = {
                "valid": False,
                "cricket_verified": False,
                "reason": "non_cricket_or_uncertain",
                "message": "Cricket batting could not be verified.",
            }
            upload = main.UploadFile(
                filename="uploaded.mp4",
                file=io.BytesIO(b"uploaded file"),
            )

            with (
                patch.object(
                    main,
                    "_store_upload",
                    new=AsyncMock(return_value=str(path)),
                ),
                patch.object(
                    main,
                    "validate_uploaded_video",
                    return_value=rejection,
                ) as validate,
                patch.object(main, "PoseDetector") as pose_detector,
            ):
                response = asyncio.run(
                    main.analyze_video(upload, expected_video_bytes=None)
                )

        validate.assert_called_once_with(str(path))
        pose_detector.assert_not_called()
        self.assertEqual(response["status"], "rejected")
        self.assertEqual(response["validation"]["reason"], rejection["reason"])
        self.assertFalse(path.exists())

    def test_analysis_endpoint_samples_pose_at_five_hz_and_returns_measurements(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "uploaded.mp4"
            path.write_bytes(b"uploaded file")
            upload = main.UploadFile(
                filename="uploaded.mp4",
                file=io.BytesIO(b"uploaded file"),
            )
            movement = {
                "frames_analyzed": 26,
                "measurements": {
                    "shoulder_line_tilt": {
                        "average": 2.5,
                        "minimum": 1.0,
                        "maximum": 4.0,
                        "count": 26,
                    },
                },
                "foot_movement": {},
            }

            captures = []

            def create_capture(video_path):
                capture = _FakeCapture(
                    video_path,
                    fps=30,
                    frame_count=150,
                )
                captures.append(capture)
                return capture

            with (
                patch.object(
                    main,
                    "_store_upload",
                    new=AsyncMock(return_value=str(path)),
                ),
                patch.object(
                    main,
                    "validate_uploaded_video",
                    return_value={"valid": True, "reason": "batting_activity_detected"},
                ),
                patch.object(
                    main.cv2,
                    "VideoCapture",
                    side_effect=create_capture,
                ),
                patch.object(main, "PoseDetector", _FakeDetector),
                patch.object(
                    main,
                    "validate_batting_video",
                    return_value={
                        "valid": True,
                        "status": "pose_data_available",
                        "detected_frames": 26,
                        "sampled_frames": 26,
                        "detection_ratio": 1.0,
                        "cricket_verified": True,
                    },
                ) as pose_validation,
                patch.object(main, "analyze_movement", return_value=movement),
            ):
                response = asyncio.run(
                    main.analyze_video(upload, expected_video_bytes=None)
                )

        pose_frames = pose_validation.call_args.args[0]
        self.assertEqual(response["status"], "success")
        self.assertEqual(response["sampled_frames"], 26)
        self.assertEqual(response["pose_detected_frames"], 26)
        self.assertEqual(len(pose_frames), 26)
        self.assertEqual(
            captures[0].requested_frames,
            video_validator.build_video_sample_indices(150, 30),
        )
        self.assertEqual(
            response["movement_analysis"]["measurements"]["shoulder_line_tilt"][
                "average"
            ],
            2.5,
        )
        self.assertIn("coaching_report", response)
        self.assertIn(
            "Shoulder alignment: average 2.50 degrees; range 1.00 to "
            "4.00 degrees across 26 measured frames.",
            response["coaching_report"]["observations"],
        )
        self.assertFalse(path.exists())

    def test_consecutive_analysis_reports_use_current_video_measurements(self):
        with tempfile.TemporaryDirectory() as directory:
            paths = [Path(directory) / "first.mp4", Path(directory) / "second.mp4"]
            for path in paths:
                path.write_bytes(b"uploaded file")

            uploads = [
                main.UploadFile(
                    filename=path.name,
                    file=io.BytesIO(b"uploaded file"),
                )
                for path in paths
            ]
            movements = [
                {
                    "frames_analyzed": 3,
                    "measurements": {
                        "shoulder_line_tilt": {
                            "average": 2.5,
                            "minimum": 1.0,
                            "maximum": 4.0,
                            "count": 3,
                        },
                    },
                    "foot_movement": {},
                },
                {
                    "frames_analyzed": 3,
                    "measurements": {
                        "shoulder_line_tilt": {
                            "average": -12.0,
                            "minimum": -16.0,
                            "maximum": -8.0,
                            "count": 3,
                        },
                    },
                    "foot_movement": {},
                },
            ]

            with (
                patch.object(
                    main,
                    "_store_upload",
                    new=AsyncMock(side_effect=[str(path) for path in paths]),
                ),
                patch.object(
                    main,
                    "validate_uploaded_video",
                    return_value={
                        "valid": True,
                        "reason": "batting_activity_detected",
                    },
                ),
                patch.object(
                    main.cv2,
                    "VideoCapture",
                    side_effect=lambda video_path: _FakeCapture(video_path),
                ),
                patch.object(main, "PoseDetector", _FakeDetector),
                patch.object(main, "analyze_movement", side_effect=movements),
            ):
                responses = [
                    asyncio.run(
                        main.analyze_video(upload, expected_video_bytes=None)
                    )
                    for upload in uploads
                ]

        first_observation = responses[0]["coaching_report"]["observations"][0]
        second_observation = responses[1]["coaching_report"]["observations"][0]
        self.assertIn("average 2.50 degrees", first_observation)
        self.assertIn("average -12.00 degrees", second_observation)
        self.assertNotEqual(first_observation, second_observation)
        self.assertEqual(responses[0]["filename"], "first.mp4")
        self.assertEqual(responses[1]["filename"], "second.mp4")

    def test_analysis_endpoint_accepts_intermittent_pose_frames(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "uploaded.mp4"
            path.write_bytes(b"uploaded file")
            upload = main.UploadFile(
                filename="uploaded.mp4",
                file=io.BytesIO(b"uploaded file"),
            )

            class IntermittentDetector:
                def detect_pose(self, _frame, timestamp_ms):
                    if timestamp_ms in {0, 400, 800}:
                        return {
                            "detected": True,
                            "landmarks": _pose_landmarks(),
                        }
                    return {"detected": False, "landmarks": []}

                def close(self):
                    pass

            with (
                patch.object(
                    main,
                    "_store_upload",
                    new=AsyncMock(return_value=str(path)),
                ),
                patch.object(
                    main,
                    "validate_uploaded_video",
                    return_value={
                        "valid": True,
                        "reason": "batting_activity_detected",
                    },
                ),
                patch.object(
                    main.cv2,
                    "VideoCapture",
                    side_effect=lambda video_path: _FakeCapture(
                        video_path,
                        fps=30,
                        frame_count=150,
                    ),
                ),
                patch.object(
                    main,
                    "PoseDetector",
                    IntermittentDetector,
                ),
            ):
                response = asyncio.run(
                    main.analyze_video(upload, expected_video_bytes=None)
                )

        self.assertEqual(response["status"], "success")
        self.assertEqual(response["sampled_frames"], 26)
        self.assertEqual(response["pose_detected_frames"], 3)
        self.assertEqual(response["pose_validation"]["detection_ratio"], 0.12)
        self.assertEqual(response["movement_analysis"]["frames_analyzed"], 3)
        self.assertEqual(
            response["movement_analysis"]["foot_movement"]["left"][
                "valid_segments"
            ],
            0,
        )
        self.assertEqual(
            response["movement_analysis"]["foot_movement"]["left"][
                "skipped_segments"
            ],
            2,
        )
        self.assertFalse(path.exists())

    def test_analysis_endpoint_reports_decode_failure_separately_from_pose(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "uploaded.mp4"
            path.write_bytes(b"uploaded file")
            upload = main.UploadFile(
                filename="uploaded.mp4",
                file=io.BytesIO(b"uploaded file"),
            )
            captures = []

            def create_capture(video_path):
                capture = _FakeCapture(
                    video_path,
                    fps=30,
                    frame_count=150,
                    fail_read_frames={6},
                )
                captures.append(capture)
                return capture

            with (
                patch.object(
                    main,
                    "_store_upload",
                    new=AsyncMock(return_value=str(path)),
                ),
                patch.object(
                    main,
                    "validate_uploaded_video",
                    return_value={"valid": True, "reason": "batting_activity_detected"},
                ),
                patch.object(
                    main.cv2,
                    "VideoCapture",
                    side_effect=create_capture,
                ),
                patch.object(main, "PoseDetector", _FakeDetector),
                patch.object(main, "analyze_movement") as analyze_movement,
            ):
                response = asyncio.run(
                    main.analyze_video(upload, expected_video_bytes=None)
                )

        self.assertEqual(response["status"], "rejected")
        self.assertEqual(
            response["validation"]["reason"],
            "corrupted_or_unsupported_video",
        )
        self.assertEqual(response["validation"]["decode_failures"], 1)
        analyze_movement.assert_not_called()
        self.assertFalse(path.exists())

    def test_analysis_endpoint_rejects_mismatched_download_byte_count(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "uploaded.mp4"
            path.write_bytes(b"complete video bytes")
            upload = main.UploadFile(
                filename="uploaded.mp4",
                file=io.BytesIO(b"complete video bytes"),
            )

            with patch.object(
                main,
                "_store_upload",
                new=AsyncMock(return_value=str(path)),
            ):
                with self.assertRaises(main.HTTPException) as raised:
                    asyncio.run(
                        main.analyze_video(
                            upload,
                            expected_video_bytes=1,
                        )
                    )

        self.assertEqual(raised.exception.status_code, 400)
        self.assertEqual(
            raised.exception.detail,
            "Uploaded video size did not match the downloaded video.",
        )
        self.assertFalse(path.exists())

    def test_pose_quality_rejection_reports_sample_count(self):
        result = movement_analyzer.validate_batting_video([], sampled_frames=8)

        self.assertFalse(result["valid"])
        self.assertEqual(result["status"], "insufficient_pose_data")
        self.assertEqual(result["detected_frames"], 0)
        self.assertEqual(result["sampled_frames"], 8)
        self.assertEqual(result["detection_ratio"], 0)


if __name__ == "__main__":
    unittest.main()
