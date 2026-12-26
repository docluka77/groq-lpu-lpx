"""Tests for the optional Layer 0 model-slice transport."""
import base64
from hashlib import sha256
import json
import os
from pathlib import Path
import struct
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import numpy as np

import layer0_inputs as data


class ProjectionInputTest(unittest.TestCase):
    def setUp(self):
        t = TemporaryDirectory()
        self.addCleanup(t.cleanup)
        self.root = Path(t.name).resolve()
        self.path = self.root / "case.json"
        self.name = "qwen2.5-1.5b"
        self.layout = data.CASES[self.name]
        self.words = np.resize(np.array([0x3F80, 0xBF00, 0, 0x8000], dtype="<u2"), (68, 1024))

    def bundle(self, raw=None):
        raw = self.words.tobytes() if raw is None else raw
        cases = dict.fromkeys(data.CASES)
        cases[self.name] = {
            "layout": list(self.layout), "data": base64.b64encode(raw).decode("ascii"),
            "sha256": sha256(raw).hexdigest()
        }
        return cases

    def unpack(self, cases, digest=None):
        self.path.write_text(json.dumps(cases))
        return data.unpack(self.path, self.name, digest or sha256(self.path.read_bytes()).hexdigest())

    def test_decode_slice(self):
        w, a, shape = self.unpack(self.bundle())
        self.assertEqual((w.shape, a.shape, shape), ((64, 1024), (4, 1024), (1536, 1536)))
        np.testing.assert_array_equal(w[0, :4], [1, -.5, 0, -0.])
        self.assertTrue(np.signbit(a[-1, 3]))

    def test_legacy_path_and_missing_pair(self):
        with patch.dict(os.environ, {}, clear=True):
            self.assertIsNone(data.configured_inputs(self.name))
            os.environ["GROQ_L0_INPUTS"] = str(self.path)
            with self.assertRaises(ValueError):
                data.configured_inputs(self.name)

    def test_digest_and_model_set(self):
        cases = self.bundle()
        with self.assertRaises(ValueError):
            self.unpack(cases, "0"*64)
        del cases["stories15M.bin"]
        with self.assertRaises(ValueError):
            self.unpack(cases)

    def test_corrupt_payload(self):
        for key, value in [("data", "!!!!"), ("sha256", "0"*64), ("layout", [1536, 64, 1024, 200])]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                cases = self.bundle()
                cases[self.name][key] = value
                self.unpack(cases)

    def test_bad_size_and_nonfinite(self):
        with self.assertRaises(ValueError):
            self.unpack(self.bundle(b"ab"))
        self.words[0, 0] = 0x7FC1
        with self.assertRaises(ValueError):
            self.unpack(self.bundle())

    def test_sharded_rows(self):
        key = data.EMBED
        path = self.root / "shard.safetensors"
        idx = self.root / "model.safetensors.index.json"
        idx.write_text(json.dumps({"weight_map": {key: path.name}}))
        words = np.arange(24, dtype="<u2").reshape(4, 6)
        desc = {key: {"shape": [4, 6], "dtype": "BF16", "data_offsets": [2, 50]}}
        h = json.dumps(desc).encode()
        path.write_bytes(struct.pack("<Q", len(h)) + h + b"ab" + words.tobytes())
        self.assertEqual(data.qwen_rows(self.root, key, 1, 2, 6, 4), words[1:3, :4].tobytes())
        for args in [(2, 3, 6, 4), (1, 2, 5, 4), (1, 2, 6, 7)]:
            with self.assertRaises(ValueError):
                data.qwen_rows(self.root, key, *args)
        path.write_bytes(path.read_bytes()[:-1])
        with self.assertRaises(ValueError):
            data.qwen_rows(self.root, key, 0, 1, 6, 4)
        idx.write_text(json.dumps({"weight_map": {key: "../shard.safetensors"}}))
        with self.assertRaises(ValueError):
            data.qwen_rows(self.root, key, 0, 1, 6, 4)

    def test_stories_offsets(self):
        name = "stories15M.bin"
        w = np.arange(128*288, dtype="<f4").reshape(128, 288)
        x = -w[:4]
        with (self.root/name).open("wb") as out:
            out.write(struct.pack("<7i", 288, 768, 6, 6, 6, -32000, 256))
            out.write(x.tobytes())
            out.seek(28 + (32000+6)*288*4)
            out.write(w.tobytes())
        self.assertEqual(data.payload(self.root, name), w.tobytes()+x.tobytes())


if __name__ == "__main__":
    unittest.main()
