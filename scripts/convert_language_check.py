# /// script
# requires-python = ">=3.11,<3.13"
# dependencies = ["torch==2.7.0", "coremltools==9.0", "transformers==4.53.0", "numpy<2.3", "safetensors"]
# ///
"""Convert CIIL/Anuvani-LID (Apache-2.0) to the Core ML model that tells Hindi from English in meetings.

    uv run scripts/convert_language_check.py MODEL_DIR OUTPUT_DIR

MODEL_DIR holds config.json, configuration_anuvani_lid.py, modeling_anuvani_lid.py and model.safetensors of
revision 3b9caa41c0a5ec5a09d38f3aecb2fa1dd6602531. OUTPUT_DIR gets LanguageCheck.mlmodelc.

The model takes exactly 4 s of 16 kHz audio, so the length masks of the original drop out. A convolution
replaces its STFT, which Core ML lacks. Everything stays in 32-bit floats: the features need the range.
"""
import importlib
import math
import subprocess
import sys
from pathlib import Path

import coremltools as ct
import coremltools.optimize.coreml as cto
import torch
import torch.nn as nn
import torch.nn.functional as F
from safetensors.torch import load_file

SAMPLES = 64_000

source, output = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
package = source.name
sys.path.insert(0, str(source.parent))
(source / "__init__.py").touch()
config_module = importlib.import_module(f"{package}.configuration_anuvani_lid")
model_module = importlib.import_module(f"{package}.modeling_anuvani_lid")

config = config_module.AnuvaniLidConfig.from_pretrained(source)
original = model_module.AnuvaniLidForAudioClassification(config).eval()
original.load_state_dict(load_file(source / "model.safetensors"))


class FourSeconds(nn.Module):
    def __init__(self, model):
        super().__init__()
        features = model.preprocessor.featurizer
        self.encoder, self.aggregator, self.decoder = model.encoder, model.layer_aggregator, model.decoder
        self.preemph, self.guard, self.hop, self.n_fft, self.pad_to = (
            features.preemph, features.log_guard, features.hop, features.n_fft, features.pad_to)
        left = (self.n_fft - features.win) // 2
        window = F.pad(features.window, (left, self.n_fft - features.win - left)).double()
        phase = 2 * math.pi * torch.arange(self.n_fft // 2 + 1).double()[:, None] * torch.arange(self.n_fft).double() / self.n_fft
        self.register_buffer("basis", (torch.cat([phase.cos(), phase.sin()]) * window)[:, None].float())
        self.register_buffer("bank", features.fb.clone())
        frames = SAMPLES // self.hop + 1
        self.frames, self.padding = frames, -frames % self.pad_to if self.pad_to else 0
        with torch.no_grad():
            steps = self.encoder.pre_encode(torch.zeros(1, frames + self.padding, config.n_mels), torch.tensor([frames]))
            _, position = self.encoder.pos_enc(steps[0])
        self.valid = int(steps[1][0])
        self.scale = math.sqrt(config.d_model)
        self.register_buffer("position", position)
        total = steps[0].shape[1]
        pad = torch.arange(total)[None] >= self.valid
        self.masked = bool(pad.any())
        self.register_buffer("pad", pad)
        self.register_buffer("attention", pad[:, None] | pad[:, :, None])
        self.total = total

    def pool(self, x):
        x = x[:, :, : self.valid]
        mean = x.mean(2)
        std = (x - mean[..., None]).pow(2).mean(2).clamp(1e-10).sqrt()
        n = self.valid
        attention = self.decoder._pooling.attention_layer(
            torch.cat([x, mean[..., None].repeat(1, 1, n), std[..., None].repeat(1, 1, n)], 1))
        weight = torch.softmax(attention, 2)
        mean = (weight * x).sum(2)
        std = (weight * (x - mean[..., None]).pow(2)).sum(2).clamp(1e-10).sqrt()
        return torch.cat([mean, std], 1)[..., None]

    def forward(self, audio):
        x = torch.cat([audio[:, :1], audio[:, 1:] - self.preemph * audio[:, :-1]], 1)[:, None]
        x = F.pad(x, (self.n_fft // 2, self.n_fft // 2), mode="reflect")
        x = F.conv1d(x, self.basis, stride=self.hop)
        half = self.n_fft // 2 + 1
        power = x[:, :half].pow(2) + x[:, half:].pow(2)
        x = torch.log(torch.matmul(self.bank, power) + self.guard)
        mean = x.mean(2, keepdim=True)
        std = ((x - mean).pow(2).sum(2, keepdim=True) / (self.frames - 1)).sqrt() + 1e-5
        x = F.pad((x - mean) / std, (0, self.padding)).transpose(1, 2)
        x = self.encoder.pre_encode.conv(x[:, None])
        x = self.encoder.pre_encode.out(x.transpose(1, 2).reshape(1, self.total, -1)) * self.scale
        outputs = []
        for layer in self.encoder.layers:
            x = layer(x, self.position, self.attention if self.masked else None, self.pad if self.masked else None)
            outputs.append(x)
        x = self.pool(self.aggregator(outputs))
        for layer in self.decoder.emb_layers:
            x = layer(x)
        return torch.softmax(self.decoder.final(x[..., 0]), -1)


model = FourSeconds(original).eval()
torch.manual_seed(0)
sample = torch.randn(1, SAMPLES) * 0.05
with torch.no_grad():
    expected = torch.softmax(original(sample, input_lengths=torch.tensor([SAMPLES])).logits, -1)
    difference = (model(sample) - expected).abs().max().item()
    assert difference < 1e-3, f"the rewritten graph differs from the original by {difference}"
    traced = torch.jit.trace(model, sample)

converted = ct.convert(
    traced, inputs=[ct.TensorType("audio", shape=(1, SAMPLES))], outputs=[ct.TensorType("probabilities")],
    convert_to="mlprogram", minimum_deployment_target=ct.target.macOS14, compute_precision=ct.precision.FLOAT32,
    compute_units=ct.ComputeUnit.CPU_AND_GPU)
converted = cto.linear_quantize_weights(
    converted, cto.OptimizationConfig(cto.OpLinearQuantizerConfig(mode="linear_symmetric", weight_threshold=4096)))
converted.short_description = "Anuvani-LID by CIIL, Apache-2.0. 4 s of 16 kHz audio to 23 language probabilities."
converted.user_defined_metadata["labels"] = ",".join(config.id2label[i] for i in range(config.num_labels))
output.mkdir(parents=True, exist_ok=True)
converted.save(str(output / "LanguageCheck.mlpackage"))
subprocess.run(["xcrun", "coremlcompiler", "compile", output / "LanguageCheck.mlpackage", output], check=True, stdout=subprocess.DEVNULL)
print(f"rewrite differs by {difference:.1e}; saved {output / 'LanguageCheck.mlmodelc'}")
