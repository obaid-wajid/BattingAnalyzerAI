
import os
import csv

DATASET_PATH = "dataset"
OUTPUT_FILE = "dataset_labels.csv"

rows = []

# Cricket videos
cricket_folder = os.path.join(DATASET_PATH, "cricket_batting")

for filename in os.listdir(cricket_folder):
    if filename.lower().endswith((".mp4", ".avi", ".mov")):

        name = filename.lower()

        if "cover_drive" in name:
            shot_type = "cover_drive"
        elif "pull_shot" in name:
            shot_type = "pull_shot"
        else:
            shot_type = "unknown"

        rows.append([
            os.path.join("dataset", "cricket_batting", filename),
            "cricket",
            shot_type
        ])

# Non-cricket videos
non_cricket_folder = os.path.join(DATASET_PATH, "non_cricket")

for filename in os.listdir(non_cricket_folder):
    if filename.lower().endswith((".mp4", ".avi", ".mov")):

        rows.append([
            os.path.join("dataset", "non_cricket", filename),
            "non_cricket",
            "not_applicable"
        ])

# Save CSV
with open(OUTPUT_FILE, "w", newline="", encoding="utf-8") as file:
    writer = csv.writer(file)

    writer.writerow(["video_path", "label", "shot_type"])
    writer.writerows(rows)

print(f"Dataset labels created successfully!")
print(f"Total videos: {len(rows)}")
print(f"Saved file: {OUTPUT_FILE}")
