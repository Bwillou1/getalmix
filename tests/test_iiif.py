import copy
import io
import json
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

from getalmix.core.guard import GuardError
from getalmix.skills.iiif_archive import assemble, matches, parse_manifest


def manifest_v3():
    return {
        "type": "Manifest",
        "id": "https://example.org/manifest",
        "label": {"en": ["Example"]},
        "items": [
            {
                "id": "https://example.org/canvas/1",
                "type": "Canvas",
                "label": {"en": ["Page 1"]},
                "items": [
                    {
                        "type": "AnnotationPage",
                        "items": [
                            {
                                "type": "Annotation",
                                "motivation": "painting",
                                "body": {
                                    "type": "Image",
                                    "id": "https://example.org/image.jpg",
                                    "width": 640,
                                    "height": 480,
                                },
                            }
                        ],
                    }
                ],
            }
        ],
    }


class IIIFParserTests(unittest.TestCase):
    def test_normalizes_presentation_three_canvas(self):
        images = parse_manifest(json.dumps(manifest_v3()), "https://example.org/manifest")
        self.assertEqual(len(images), 1)
        self.assertEqual(images[0].url, "https://example.org/image.jpg")
        self.assertEqual(images[0].label, "Page 1")
        self.assertEqual(images[0].width, 640)

    def test_same_image_on_different_canvases_is_preserved(self):
        document = manifest_v3()
        document["items"].append(copy.deepcopy(document["items"][0]))
        document["items"][1]["id"] = "https://example.org/canvas/2"
        images = parse_manifest(document, "https://example.org/manifest")
        self.assertEqual(len(images), 2)
        self.assertNotEqual(images[0].canvas_id, images[1].canvas_id)

    def test_supports_presentation_two_resource_shape(self):
        document = {
            "@type": "sc:Manifest",
            "sequences": [{
                "canvases": [{
                    "@id": "https://example.org/canvas/1",
                    "images": [{
                        "resource": {"@id": "https://example.org/old.png", "@type": "dctypes:Image"}
                    }],
                }]
            }],
        }
        images = parse_manifest(document, "https://example.org/manifest")
        self.assertEqual(images[0].url, "https://example.org/old.png")

    def test_rejects_non_manifest_and_unsafe_image_urls(self):
        with self.assertRaises(GuardError):
            parse_manifest({"type": "Collection"}, "https://example.org/manifest")
        document = manifest_v3()
        document["items"][0]["items"][0]["items"][0]["body"]["id"] = "file:///tmp/secret"
        with self.assertRaises(GuardError):
            parse_manifest(document, "https://example.org/manifest")

    def test_matches_iiif_but_not_hls(self):
        self.assertTrue(matches("https://example.org/manifest.json"))
        self.assertTrue(matches("https://example.org/manifest", json.dumps(manifest_v3())))
        self.assertFalse(matches("https://example.org/media.m3u8"))


class IIIFIntegrationTests(unittest.TestCase):
    def test_assemble_writes_deterministic_archive(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with patch("getalmix.skills.iiif_archive._fetch_text", return_value=json.dumps(manifest_v3())), patch(
                "getalmix.skills.iiif_archive._open_url",
                side_effect=lambda *args, **kwargs: io.BytesIO(b"image bytes"),
            ):
                result = assemble(
                    "https://example.org/manifest",
                    output_dir=root,
                    output_name="archive",
                )
            output = Path(result["output"])
            self.assertEqual(output.name, "archive.zip")
            with zipfile.ZipFile(output) as archive:
                self.assertIn("images/image-0001.jpg", archive.namelist())
                normalized = json.loads(archive.read("iiif-manifest.json"))
                self.assertEqual(normalized["images"][0]["label"], "Page 1")
            self.assertEqual(result["metadata"]["images"], 1)


if __name__ == "__main__":
    unittest.main()
