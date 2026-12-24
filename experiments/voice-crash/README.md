# 声の見分けのクラッシュの測定

Core ML が、声の見分けの途中でアプリごと落ちる割合を測る道具です。原因と直し方は [docs/voice-separation.md](../../docs/voice-separation.md) の「アプリごと落ちないように」にあります。音は鳴らさず、録音もしません。使う音声は、合成した場面（`Packages/MeetingSpeakers/Scenes/turns`）です。

```sh
./scripts/fetch-voice-models.sh
swift build -c release --package-path experiments/voice-crash
python3 experiments/voice-crash/measure.py experiments/voice-crash/.build/release/VoiceCrash .deps/voice-models \
    Packages/MeetingSpeakers/Scenes/turns/other.m4a 3 3 3 rows-PldaRho sync+rows-PldaRho base app
```

数字は順に、1つの形にかける分、同時に動かす数、横で計算だけをする process の数です。いちばん落ちるのは macOS 15 で、GitHub の `macos-15` の実行機なら、`rows-PldaRho` が 1 分に 10 回ほど落ちます。

| 形 | 何をするか |
|---|---|
| `base` | FluidAudio をそのまま使う（直す前のアプリ） |
| `app` | アプリのコード（`VoiceSeparation`）で声を見分ける |
| `serial` | `base` で、Core ML に聞くのを1つずつにする |
| `cpu` | `base` で、どのモデルも CPU だけで動かす |
| `rows-<モデル>` | 1つのモデルに `await` で聞き続け、入力の件数を毎回変える |
| `same-<モデル>` | 同じく `await` で、件数はいつも1件 |
| `batch-<モデル>` | 1つのモデルに、一括の `predictions(from:)` で聞き続ける |
| `sync+…` | アプリの `SynchronousModel` をかぶせる |

FluidAudio を上げたら、`SynchronousModelTests` が、`await` のままの予測がないことを確かめます。Core ML の中で非同期に投げた数は、次で数えられます。

```sh
clang -dynamiclib -undefined dynamic_lookup -o /tmp/count.dylib experiments/voice-crash/count.c
DYLD_INSERT_LIBRARIES=/tmp/count.dylib experiments/voice-crash/.build/release/VoiceCrash app .deps/voice-models \
    Packages/MeetingSpeakers/Scenes/turns/other.m4a 1
```
