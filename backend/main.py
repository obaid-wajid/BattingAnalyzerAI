
import logging
import os
import tempfile
from pathlib import Path

import cv2
from fastapi import FastAPI, UploadFile, File, Form, HTTPException

from coaching_report import build_coaching_report
from pose_detector import PoseDetector
from movement_analyzer import (
    analyze_movement,
    validate_batting_video
)
from video_validator import (
    build_video_sample_indices,
    get_video_metadata,
    validate_uploaded_video,
)


logger = logging.getLogger(__name__)


app = FastAPI(
    title="Batting Analyzer API",
    description="Backend API for AI-powered cricket batting analysis",
    version="1.3.0"
)


async def _store_upload(file: UploadFile):
    suffix = Path(file.filename or "").suffix.lower() or ".bin"
    temp_path = None
    complete = False

    try:
        with tempfile.NamedTemporaryFile(
            delete=False,
            suffix=suffix,
        ) as temp_file:
            temp_path = temp_file.name

            while True:
                chunk = await file.read(1024 * 1024)
                if not chunk:
                    break
                temp_file.write(chunk)

        complete = True
        return temp_path
    finally:
        if not complete and temp_path and os.path.exists(temp_path):
            os.remove(temp_path)


@app.get("/")
def home():
    return {
        "message": "Batting Analyzer API is running!",
        "status": "success"
    }


@app.get("/health")
def health_check():
    return {"status": "healthy"}


@app.post("/validate-video")
async def validate_video(file: UploadFile = File(...)):
    temp_path = None

    try:
        temp_path = await _store_upload(file)
        validation = validate_uploaded_video(temp_path)
        return {
            "status": "accepted" if validation["valid"] else "rejected",
            "filename": Path(file.filename or "video").name,
            "validation": validation,
            "message": validation["message"],
        }
    finally:
        if temp_path and os.path.exists(temp_path):
            os.remove(temp_path)
        await file.close()


@app.post("/analyze-video")
async def analyze_video(
    file: UploadFile = File(...),
    expected_video_bytes: int | None = Form(default=None),
):

    temp_path = None
    cap = None
    detector = None

    try:
        temp_path = await _store_upload(file)
        actual_video_bytes = os.path.getsize(temp_path)
        logger.info(
            "Analysis upload received: expected_bytes=%s actual_bytes=%d",
            expected_video_bytes,
            actual_video_bytes,
        )
        if (
            expected_video_bytes is not None
            and expected_video_bytes != actual_video_bytes
        ):
            logger.error(
                "Analysis upload byte count mismatch: expected=%d actual=%d",
                expected_video_bytes,
                actual_video_bytes,
            )
            raise HTTPException(
                status_code=400,
                detail="Uploaded video size did not match the downloaded video.",
            )

        # Revalidate on the backend; the mobile validation result is not trusted.
        validation = validate_uploaded_video(temp_path)

        if not validation["valid"]:
            logger.warning(
                "Analysis rejected by cricket activity validation: "
                "reason=%s feature_frames=%s sampled_frames=%s "
                "mean_cricket_probability=%s high_confidence_frame_ratio=%s",
                validation.get("reason"),
                validation.get("feature_frames"),
                validation.get("sampled_frames"),
                validation.get("mean_cricket_probability"),
                validation.get("high_confidence_frame_ratio"),
            )
            return {
                "status": "rejected",
                "filename": file.filename,
                "validation": validation,
                "message": validation["message"]
            }

        # STEP 2: Open verified video.
        cap = cv2.VideoCapture(temp_path)

        if not cap.isOpened():
            raise HTTPException(
                status_code=400,
                detail="Unable to read this video."
            )

        metadata = get_video_metadata(cap)
        fps = metadata["fps"]
        total_frames = int(metadata["total_frames"])

        if fps <= 0 or total_frames <= 0:
            raise HTTPException(
                status_code=400,
                detail="Invalid video information."
            )

        duration = total_frames / fps

        if duration > 120:
            raise HTTPException(
                status_code=400,
                detail="Video must not exceed 2 minutes."
            )

        frame_indices = build_video_sample_indices(total_frames, fps)
        logger.info(
            "Analysis video metadata: bytes=%d fps=%.3f frames=%d "
            "duration_seconds=%.3f dimensions=%dx%d "
            "orientation_metadata=%s orientation_auto=%s",
            actual_video_bytes,
            fps,
            total_frames,
            duration,
            round(metadata["width"]),
            round(metadata["height"]),
            metadata["orientation_metadata"],
            metadata["orientation_auto"],
        )
        logger.info(
            "Analysis sampling: samples=%d first_indices=%s last_indices=%s",
            len(frame_indices),
            frame_indices[:5],
            frame_indices[-5:],
        )

        # STEP 3: Initialize pose detector.
        detector = PoseDetector()

        sampled_frames = len(frame_indices)
        decoded_frames = 0
        detected_frames = 0

        pose_frames = []
        decode_failures = []

        for sample_index, frame_number in enumerate(frame_indices):
            if not cap.set(cv2.CAP_PROP_POS_FRAMES, frame_number):
                decode_failures.append((frame_number, "seek"))
                logger.warning(
                    "Analysis could not seek to sampled frame %d",
                    frame_number,
                )
                continue

            success, frame = cap.read()

            if not success or frame is None or frame.size == 0:
                decode_failures.append((frame_number, "read"))
                logger.warning(
                    "Analysis could not decode sampled frame %d",
                    frame_number,
                )
                continue

            decoded_frames += 1
            if decoded_frames == 1:
                logger.info(
                    "First decoded analysis frame: index=%d shape=%s dtype=%s",
                    frame_number,
                    frame.shape,
                    frame.dtype,
                )

            timestamp_ms = int(
                (frame_number / fps) * 1000
            )

            pose_result = detector.detect_pose(
                frame,
                timestamp_ms
            )

            if pose_result["detected"]:
                detected_frames += 1

                pose_frames.append({
                    "sample_index": sample_index,
                    "timestamp_ms": timestamp_ms,
                    "landmarks": pose_result["landmarks"]
                })

        if decode_failures:
            logger.error(
                "Analysis video decode incomplete: decoded=%d requested=%d "
                "failures=%s",
                decoded_frames,
                sampled_frames,
                decode_failures[:10],
            )
            return {
                "status": "rejected",
                "filename": file.filename,
                "validation": {
                    "valid": False,
                    "reason": "corrupted_or_unsupported_video",
                    "message": (
                        "The video could not be decoded consistently during "
                        "analysis. Please upload the video again."
                    ),
                    "sampled_frames": sampled_frames,
                    "decoded_frames": decoded_frames,
                    "decode_failures": len(decode_failures),
                },
                "video_metadata": metadata,
                "message": (
                    "The video could not be decoded consistently during "
                    "analysis. Please upload the video again."
                ),
            }

        # STEP 4: Validate pose-data quality.
        pose_validation = validate_batting_video(
            pose_frames,
            sampled_frames
        )

        if not pose_validation["valid"]:
            logger.warning(
                "Analysis rejected by pose-quality validation: status=%s "
                "detected_frames=%s sampled_frames=%s detection_ratio=%s",
                pose_validation.get("status"),
                pose_validation.get("detected_frames"),
                pose_validation.get("sampled_frames"),
                pose_validation.get("detection_ratio"),
            )
            return {
                "status": "rejected",
                "filename": file.filename,
                "validation": pose_validation,
                "video_metadata": metadata,
                "message": pose_validation["message"]
            }

        pose_validation["cricket_verified"] = True
        pose_validation["message"] = (
            "Cricket batting activity passed video and pose-quality checks."
        )

        # STEP 5: Analyze movement.
        movement_results = analyze_movement(
            pose_frames
        )
        coaching_report = build_coaching_report(
            movement_results,
            pose_validation,
        )

        logger.info(
            "Video movement analysis completed: sampled_frames=%d "
            "pose_detected_frames=%d movement_frames=%s",
            sampled_frames,
            detected_frames,
            movement_results.get("frames_analyzed"),
        )

        return {
            "status": "success",
            "filename": file.filename,
            "duration_seconds": round(duration, 2),
            "fps": round(fps, 2),
            "total_frames": total_frames,
            "sampled_frames": sampled_frames,
            "decoded_frames": decoded_frames,
            "pose_detected_frames": detected_frames,
            "pose_not_detected_frames": (
                sampled_frames - detected_frames
            ),
            "registered_video_validation": validation,
            "pose_validation": pose_validation,
            "video_metadata": metadata,
            "pose_frames": pose_frames,
            "movement_analysis": movement_results,
            "coaching_report": coaching_report,
            "message": (
                "Cricket batting video passed conservative activity "
                "and pose quality checks."
            )
        }

    except HTTPException as error:
        logger.warning(
            "Video movement analysis returned HTTP error: status=%d detail=%s",
            error.status_code,
            error.detail,
        )
        raise
    except Exception:
        logger.exception("Unexpected error during video movement analysis")
        raise

    finally:
        if detector is not None:
            detector.close()

        if cap is not None:
            cap.release()

        if temp_path and os.path.exists(temp_path):
            os.remove(temp_path)

        await file.close()
