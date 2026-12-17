// Offline WebRTC AEC3 on raw mono Float32 16 kHz files.
//   aec3-offline <ref.f32> <mic.f32> <out.f32> <stream-delay-ms> [ns]
// Only the echo canceller (plus WebRTC's high-pass) runs, unless "ns" adds noise suppression.
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <vector>
#include <webrtc/modules/audio_processing/include/audio_processing.h>

int main(int argc, char **argv) {
    if (argc < 5) {
        std::cerr << "usage: " << argv[0] << " <ref.f32> <mic.f32> <out.f32> <stream-delay-ms> [ns]\n";
        return EXIT_FAILURE;
    }
    std::ifstream ref_file(argv[1], std::ios::binary), mic_file(argv[2], std::ios::binary);
    std::ofstream out_file(argv[3], std::ios::binary);
    const int delay_ms = std::atoi(argv[4]);
    const bool ns = argc > 5 && std::string(argv[5]) == "ns";

    auto apm = webrtc::AudioProcessingBuilder().Create();
    webrtc::AudioProcessing::Config config;
    config.echo_canceller.enabled = true;
    config.echo_canceller.mobile_mode = false;
    config.high_pass_filter.enabled = true;
    config.noise_suppression.enabled = ns;
    apm->ApplyConfig(config);

    constexpr int rate = 16000, frame = rate / 100;
    webrtc::StreamConfig stream(rate, 1);
    std::vector<float> ref(frame), mic(frame), out(frame);
    while (ref_file.read(reinterpret_cast<char *>(ref.data()), frame * sizeof(float)) &&
           mic_file.read(reinterpret_cast<char *>(mic.data()), frame * sizeof(float))) {
        const float *ref_in[] = {ref.data()};
        float *ref_out[] = {ref.data()};
        apm->ProcessReverseStream(ref_in, stream, stream, ref_out);
        apm->set_stream_delay_ms(delay_ms);
        const float *mic_in[] = {mic.data()};
        float *mic_out[] = {out.data()};
        apm->ProcessStream(mic_in, stream, stream, mic_out);
        out_file.write(reinterpret_cast<const char *>(out.data()), frame * sizeof(float));
    }
    return EXIT_SUCCESS;
}
