
import os
import tempfile
from pathlib import Path

import cv2
from fastapi import FastAPI, UploadFile, File, HTTPException

from pose_detector import PoseDetector
from movement_analyzer import (
    analyze_movement,
    validate_batting_video
)
from video_validator import validate_uploaded_video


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
async def analyze_video(file: UploadFile = File(...)):

    temp_path = None
    cap = None
    detector = None

    try:
        temp_path = await _store_upload(file)

        # Revalidate on the backend; the mobile validation result is not trusted.
        validation = validate_uploaded_video(temp_path)

        if not validation["valid"]:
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

        fps = cap.get(cv2.CAP_PROP_FPS)

        total_frames = int(
            cap.get(cv2.CAP_PROP_FRAME_COUNT)
        )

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

        # STEP 3: Initialize pose detector.
        detector = PoseDetector()

        sampled_frames = 0
        detected_frames = 0

        frame_interval = max(int(fps), 1)

        pose_frames = []

        # Process approximately one frame per second.
        for frame_number in range(
            0,
            total_frames,
            frame_interval
        ):

            cap.set(
                cv2.CAP_PROP_POS_FRAMES,
                frame_number
            )

            success, frame = cap.read()

            if not success:
                break

            timestamp_ms = int(
                (frame_number / fps) * 1000
            )

            pose_result = detector.detect_pose(
                frame,
                timestamp_ms
            )

            sampled_frames += 1

            if pose_result["detected"]:
                detected_frames += 1

                pose_frames.append({
                    "timestamp_ms": timestamp_ms,
                    "landmarks": pose_result["landmarks"]
                })

        # STEP 4: Validate pose-data quality.
        pose_validation = validate_batting_video(
            pose_frames,
            sampled_frames
        )

        if not pose_validation["valid"]:
            return {
                "status": "rejected",
                "filename": file.filename,
                "validation": pose_validation,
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

        return {
            "status": "success",
            "filename": file.filename,
            "duration_seconds": round(duration, 2),
            "fps": round(fps, 2),
            "total_frames": total_frames,
            "sampled_frames": sampled_frames,
            "pose_detected_frames": detected_frames,
            "pose_not_detected_frames": (
                sampled_frames - detected_frames
            ),
            "registered_video_validation": validation,
            "pose_validation": pose_validation,
            "pose_frames": pose_frames,
            "movement_analysis": movement_results,
            "message": (
                "Cricket batting video passed conservative activity "
                "and pose quality checks."
            )
        }

    finally:
        if detector is not None:
            detector.close()

        if cap is not None:
            cap.release()

        if temp_path and os.path.exists(temp_path):
            os.remove(temp_path)

        await file.close()
