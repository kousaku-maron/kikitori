# 声の見分けの測定

アプリの声の見分け（[docs/voice-separation.md](../../docs/voice-separation.md)）の精度と時間を測る道具です。結果と、方式を選んだ理由もその文書にあります。音は鳴らさず、録音もしません。

```sh
./scripts/fetch-voice-models.sh
python3 experiments/voices/make-conversations.py /tmp/voices     # say の声で架空の会話を作る（約 40 秒）
KIKITORI_VOICE_EVAL=/tmp/voices swift test --filter testWriteRTTMs  # 各 wav の横に <名前>.hyp.rttm を書く
python3 experiments/voices/confusion.py /tmp/voices/three.rttm /tmp/voices/three.hyp.rttm
swift run --package-path experiments/voices VoiceScore /tmp/voices/three.rttm /tmp/voices/three.hyp.rttm 60 120
```

- `KIKITORI_VOICE_PEOPLE=4` を付けると、話している人の数の下限を渡します。アプリは、Meet の画面で話しているのが見えた人の数を渡します。
- `testWriteRTTMs` はデバッグビルドなので、アプリより遅くなります。時間は、アプリのログの `voices: 4 in 18.0 s` で確かめてください。
- `confusion.py` は、違う声にまとめた時間の割合（confusion）を出します。
- `VoiceScore` は、Meet の画面が最初の何秒かだけ見えていたことにして、そのあとの発話に付いた名前を数えます。`right` は正しい名前、`wrong` は違う名前、`none` は「相手」のままの割合です。名前を決めるのはアプリと同じ `SpeakerNamer` です。
- 本物の会議では、[AMI Corpus](https://groups.inf.ed.ac.uk/ami/corpus/)（CC-BY-4.0）の `Mix-Headset.wav` と、[BUTSpeechFIT/AMI-diarization-setup](https://github.com/BUTSpeechFIT/AMI-diarization-setup) の `only_words` の正解（RTTM）を使いました。音声はリポジトリに入れません。
