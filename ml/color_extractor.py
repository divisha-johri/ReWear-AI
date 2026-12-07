# ml/color_extractor.py
import cv2
import numpy as np
from sklearn.cluster import KMeans
from ml.config import BASIC_COLORS_RGB


def _closest_color_name(rgb_tuple: tuple[int, int, int]) -> str:
    """Find the nearest human-readable color name using Euclidean RGB distance."""
    r, g, b = rgb_tuple
    min_dist = float("inf")
    closest_name = "unknown"

    for name, (cr, cg, cb) in BASIC_COLORS_RGB.items():
        dist = ((r - cr) ** 2 + (g - cg) ** 2 + (b - cb) ** 2) ** 0.5
        if dist < min_dist:
            min_dist = dist
            closest_name = name

    return closest_name


def _rgb_to_hex(rgb_tuple: tuple[int, int, int]) -> str:
    return "#{:02X}{:02X}{:02X}".format(*rgb_tuple)


def extract_dominant_colors(image_path: str, k: int = 3) -> dict:
    """
    Extracts the dominant garment color from an image file.
    Crops the center 50% to ignore background clutter.
    """
    img_bgr = cv2.imread(image_path)
    if img_bgr is None:
        raise ValueError(f"Could not read image at path: {image_path}")

    # Convert BGR (OpenCV default) to standard RGB
    img_rgb = cv2.cvtColor(img_bgr, cv2.COLOR_BGR2RGB)

    # Crop center 50% (from 25% to 75% on both axes)
    h, w, _ = img_rgb.shape
    cropped = img_rgb[h // 4 : (3 * h) // 4, w // 4 : (3 * w) // 4]

    # Downsample to 100x100 for fast K-Means clustering
    resized = cv2.resize(cropped, (100, 100), interpolation=cv2.INTER_AREA)
    pixels = resized.reshape(-1, 3)

    kmeans = KMeans(n_clusters=k, n_init=10, random_state=42)
    labels = kmeans.fit_predict(pixels)
    centers = kmeans.cluster_centers_.astype(int)

    # Sort clusters by how many pixels belong to each (most dominant first)
    counts = np.bincount(labels)
    sorted_indices = np.argsort(-counts)

    dominant_hexes = []
    dominant_names = []
    for idx in sorted_indices:
        rgb = tuple(int(c) for c in centers[idx])
        dominant_hexes.append(_rgb_to_hex(rgb))
        name = _closest_color_name(rgb)
        if name not in dominant_names:
            dominant_names.append(name)

    return {
        "primary_color": dominant_names[0],
        "color_palette_names": dominant_names,
        "dominant_hex_codes": dominant_hexes,
    }


if __name__ == "__main__":
    # Quick manual test: drop any clothing photo in your folder and test it!
    import sys
    if len(sys.argv) > 1:
        print(extract_dominant_colors(sys.argv[1]))
    else:
        print("Usage: python -m ml.color_extractor path/to/shirt.jpg")