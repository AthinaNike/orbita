import Foundation
import Testing

@testable import OsaurusCore

/// The composer decided audio from the model NAME. The checkpoint-fact answer
/// already existed in `ModelMediaCapabilities.from(directory:modelId:)`, which
/// scans the safetensors index for `embed_audio.embedding_projection` —
/// nothing on the composer path reached it.
///
/// Live consequence, seen in the dev app on gemma-4 E2B-it-8bit (a bundle that
/// DOES carry that tensor): the attach panel read "Select files to attach
/// (image supported)" and every `.wav` row was greyed out, so an audio-capable
/// model could not be handed audio at all.
@Suite("composer audio capability comes from the checkpoint")
struct ComposerAudioCapabilityTests {

    /// A bundle with no audio tensors must stay unsupported — 26B-A4B ships no
    /// audio weights, so offering audio there would be a lie that fails at
    /// generation time rather than at the picker.
    @Test("no audio tensors means no audio, regardless of family")
    func absentTensorsStayUnsupported() {
        let caps = ModelMediaCapabilities.composerCapabilities(
            modelId: "OsaurusAI/gemma-4-26B-A4B-it-qat-JANG_4M",
            fallbackSupportsImages: true,
            localModelType: "gemma4",
            localHasAudioTensors: false)
        #expect(!caps.supportsAudio)
    }

}
