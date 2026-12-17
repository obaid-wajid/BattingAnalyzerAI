
import os
import csv
import math
import cv2
import sys

BASE_DIR = os.path.dirname(
    os.path.dirname(os.path.abspath(__file__))
)

sys.path.insert(0, BASE_DIR)

from pose_detector import PoseDetector

BASE_DIR = os.path.dirname(
    os.path.dirname(os.path.abspath(__file__))
)

DATASET_DIR = os.path.join(BASE_DIR, "dataset")
LABELS_FILE = os.path.join(BASE_DIR, "dataset_labels.csv")

OUTPUT_DIR = os.path.join(
    os.path.dirname(os.path.abspath(__file__)),
    "features"
)

OUTPUT_FILE = os.path.join(
    OUTPUT_DIR,
    "frame_features.csv"
)


def distance(a, b):
    return math.sqrt(
        (a["x"] - b["x"]) ** 2 +
        (a["y"] - b["y"]) ** 2
    )


def calculate_angle(a, b, c):
    ba = (a["x"] - b["x"], a["y"] - b["y"])
    bc = (c["x"] - b["x"], c["y"] - b["y"])

    dot = ba[0] * bc[0] + ba[1] * bc[1]

    mag_ba = math.sqrt(ba[0] ** 2 + ba[1] ** 2)
    mag_bc = math.sqrt(bc[0] ** 2 + bc[1] ** 2)

    if mag_ba == 0 or mag_bc == 0:
        return None

    cosine = dot / (mag_ba * mag_bc)
    cosine = max(-1, min(1, cosine))

    return round(math.degrees(math.acos(cosine)), 2)


def get_landmarks(landmarks):
    return {
        p["name"]: p
        for p in landmarks
        if p["visibility"] >= 0.5
    }


def extract_features(landmarks):
    p = get_landmarks(landmarks)

    required = [
        "left_shoulder", "right_shoulder",
        "left_hip", "right_hip",
        "left_elbow", "right_elbow",
        "left_wrist", "right_wrist",
        "left_knee", "right_knee",
        "left_ankle", "right_ankle",
        "nose"
    ]

    if not all(name in p for name in required):
        return None

    shoulder_width = distance(
        p["left_shoulder"],
        p["right_shoulder"]
    )

    if shoulder_width < 1:
        return None

    shoulder_angle = math.degrees(
        math.atan2(
            p["right_shoulder"]["y"] - p["left_shoulder"]["y"],
            p["right_shoulder"]["x"] - p["left_shoulder"]["x"]
        )
    )

    hip_angle = math.degrees(
        math.atan2(
            p["right_hip"]["y"] - p["left_hip"]["y"],
            p["right_hip"]["x"] - p["left_hip"]["x"]
        )
    )

    shoulder_mid_x = (
        p["left_shoulder"]["x"] +
        p["right_shoulder"]["x"]
    ) / 2

    shoulder_mid_y = (
        p["left_shoulder"]["y"] +
        p["right_shoulder"]["y"]
    ) / 2

    return {
        "shoulder_tilt": round(shoulder_angle, 2),
        "hip_tilt": round(hip_angle, 2),

        "left_knee_angle": calculate_angle(
            p["left_hip"],
            p["left_knee"],
            p["left_ankle"]
        ),

        "right_knee_angle": calculate_angle(
            p["right_hip"],
            p["right_knee"],
            p["right_ankle"]
        ),

        "left_elbow_angle": calculate_angle(
            p["left_shoulder"],
            p["left_elbow"],
            p["left_wrist"]
        ),

        "right_elbow_angle": calculate_angle(
            p["right_shoulder"],
            p["right_elbow"],
            p["right_wrist"]
        ),

        "left_wrist_distance": round(
            distance(p["left_wrist"], p["left_shoulder"])
            / shoulder_width, 3
        ),

        "right_wrist_distance": round(
            distance(p["right_wrist"], p["right_shoulder"])
            / shoulder_width, 3
        ),

        "head_offset": round(
            math.sqrt(
                (p["nose"]["x"] - shoulder_mid_x) ** 2 +
                (p["nose"]["y"] - shoulder_mid_y) ** 2
            ) / shoulder_width, 3
        )
    }


def load_labels():
    labels = {}

    with open(LABELS_FILE, "r", newline="", encoding="utf-8-sig") as file:
        reader = csv.DictReader(file)

        for row in reader:
            filename = os.path.basename(row["video_path"])

            labels[filename] = {
                "label": row["label"],
                "shot_type": row["shot_type"]
            }

    return labels


def main():
    os.makedirs(OUTPUT_DIR, exist_ok=True)

    labels = load_labels()
    output_rows = []

    total_videos = 0
    total_frames = 0
    detected_frames = 0

    for root, _, files in os.walk(DATASET_DIR):
        for filename in sorted(files):

            if not filename.lower().endswith(
                (".mp4", ".avi", ".mov")
            ):
                continue

            if filename not in labels:
                print("Skipping unlabeled video:", filename)
                continue

            video_path = os.path.join(root, filename)

            print("\nProcessing:", filename)

            cap = cv2.VideoCapture(video_path)

            if not cap.isOpened():
                print("Could not open video.")
                continue

            fps = cap.get(cv2.CAP_PROP_FPS)

            if fps <= 0:
                print("Invalid video FPS.")
                cap.release()
                continue

            frame_interval = max(1, round(fps / 5))

            detector = PoseDetector()

            frame_index = 0
            video_detected = 0

            try:
                while True:
                    success, frame = cap.read()

                    if not success:
                        break

                    if frame_index % frame_interval == 0:

                        timestamp_ms = round(
                            frame_index / fps * 1000
                        )

                        result = detector.detect_pose(
                            frame,
                            timestamp_ms
                        )

                        total_frames += 1

                        if result["detected"]:

                            features = extract_features(
                                result["landmarks"]
                            )

                            if features is not None:

                                output_rows.append({
                                    "filename": filename,
                                    "timestamp_seconds": round(
                                        frame_index / fps, 2
                                    ),
                                    "label": labels[filename]["label"],
                                    "shot_type": labels[filename]["shot_type"],
                                    **features
                                })

                                detected_frames += 1
                                video_detected += 1

                    frame_index += 1

            finally:
                detector.close()
                cap.release()

            total_videos += 1

            print("Detected feature frames:", video_detected)

    if not output_rows:
        print("\nNo features extracted. Check the dataset and labels.")
        return

    with open(OUTPUT_FILE, "w", newline="", encoding="utf-8") as file:

        writer = csv.DictWriter(
            file,
            fieldnames=output_rows[0].keys()
        )

        writer.writeheader()
        writer.writerows(output_rows)

    print("\n========== EXTRACTION COMPLETE ==========")
    print("Videos processed:", total_videos)
    print("Frames sampled:", total_frames)
    print("Feature frames extracted:", detected_frames)
    print("Output:", OUTPUT_FILE)


if __name__ == "__main__":
    main()
