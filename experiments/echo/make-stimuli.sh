#!/bin/sh
# Renders the far-end (played through the speakers) and near-end (mixed in digitally) speech.
set -eu
OUT="${1:-stimuli}"
mkdir -p "$OUT"
say -v Kyoko -o "$OUT/far1.aiff" "本日はお時間をいただきありがとうございます。まず先週の進捗について共有させてください。新しい機能のリリースは予定どおり来週の水曜日に行う見込みです。テストの結果、大きな問題は見つかっていませんが、いくつか細かい不具合が残っています。それらは今週中に直す予定です。次に、来月の計画についてご相談したいことがあります。予算の配分と、採用の進め方について、ご意見をいただけますか。"
say -v "Rocko (Japanese (Japan))" -o "$OUT/far2.aiff" "はい、その点については私も同じ意見です。ただ、スケジュールが少しきついので、優先順位を決めてから進めたほうがいいと思います。まずは顧客からの要望が多い機能を先にやりましょう。"
say -v "Flo (Japanese (Japan))" -o "$OUT/far3.aiff" "補足させてください。先月のデータを見ると、利用者の半分以上が週に三回以上アプリを開いています。この傾向が続けば、来年の目標は十分に達成できる見込みです。"
say -v "Reed (Japanese (Japan))" -o "$OUT/near.aiff" "ありがとうございます。リリースの日程は問題ありません。予算については、まず開発の人員を優先したいと考えています。採用は来月から始めて、三か月で二人を目標にしましょう。"
afconvert -f WAVE -d LEF32@48000 -c 1 "$OUT/near.aiff" "$OUT/near.wav"
echo "stimuli in $OUT"
