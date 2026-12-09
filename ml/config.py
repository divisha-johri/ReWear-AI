"""Configuration constants for the ReWear AI vision and ML pipeline."""

MVP_CATEGORIES: list[str] = [
    "shirt",
    "T-shirt",
    "jeans",
    "trousers",
    "dress",
    "skirt",
    "jacket",
    "shoes",
    "accessories",
]

UNCERTAINTY_THRESHOLD: float = 0.40
CONFIDENCE_THRESHOLD: float = UNCERTAINTY_THRESHOLD
SIMILARITY_THRESHOLD: float = 0.82

IMAGE_SIZE: tuple[int, int] = (224, 224)
IMAGENET_MEAN: tuple[float, float, float] = (0.485, 0.456, 0.406)
IMAGENET_STD: tuple[float, float, float] = (0.229, 0.224, 0.225)

BASIC_COLORS_RGB: dict[str, tuple[int, int, int]] = {
    "black": (20, 20, 20),
    "white": (245, 245, 245),
    "off-white": (240, 236, 226),
    "cream": (245, 238, 214),
    "gray": (128, 128, 128),
    "light gray": (192, 192, 192),
    "charcoal": (54, 62, 70),
    "beige": (214, 198, 170),
    "tan": (196, 164, 124),
    "brown": (120, 72, 40),
    "navy": (26, 42, 82),
    "blue": (46, 98, 184),
    "light blue": (132, 178, 222),
    "teal": (32, 128, 128),
    "green": (46, 125, 68),
    "olive": (104, 114, 56),
    "yellow": (232, 198, 48),
    "orange": (224, 118, 38),
    "red": (196, 38, 46),
    "maroon": (118, 24, 38),
    "pink": (228, 146, 170),
    "purple": (116, 62, 148),
}
