#!/bin/bash
# 音频输出通路初始化（全系共用一份）
#
# ES8388（Cat-3 / Cat-5）：
#   镜像里 /var/lib/alsa/asound.state 记录的 OUT1/OUT2 是 false，而模拟输出是
#   DAC -> Left Mixer -> Left Out 1 -> OUT1 -> LOUT1 -> Headphone。OUT1 一关，
#   DAPM 找不到到 Headphone 的完整通路，整条链不上电：aplay 正常但 3.5mm 无声。
#
# RK809 / RK817（Cat-0 / Cat-1 / Cat-2，PMIC 内置 codec）：
#   驱动 probe 里 `rk817->playback_path = OFF`，dts 也没给 rockchip,playback-path，
#   所以默认不选任何模拟输出 —— 同样表现为 aplay 正常、耳机无声。
#   必须显式把 "Playback Path" 设成 HP（枚举：OFF/RCV/SPK/HP/HP_NO_MIC/BT/SPK_HP）。
#
# 只改"功能使能"类开关，不碰用户调过的音量（音量仅在为 0 时兜底）。

set -u

CARD=""
CARD_ID=""
for c in /proc/asound/card[0-9]*; do
    [ -r "$c/id" ] || continue
    id=$(cat "$c/id" 2>/dev/null)
    case "$id" in
        *es8388*|rockchipes8388*|*rk809*|*rk817*)
            CARD=$(basename "$c" | sed 's/^card//')
            CARD_ID=$id
            break
            ;;
    esac
done

[ -n "$CARD" ] || exit 0
command -v amixer >/dev/null 2>&1 || exit 0

# 音量只在被静音/归零时兜底到 70%，避免覆盖用户调过的值
set_nonzero() {
    local v
    v=$(amixer -c "$CARD" sget "$1" 2>/dev/null \
        | grep -oE 'Playback [0-9]+' | head -1 | awk '{print $2}')
    [ -n "${v:-}" ] || return 0
    [ "$v" -eq 0 ] && amixer -c "$CARD" sset "$1" 70% >/dev/null 2>&1
    return 0
}

case "$CARD_ID" in
    *es8388*)
        amixer -c "$CARD" sset OUT1 on       >/dev/null 2>&1
        amixer -c "$CARD" sset Headphone on  >/dev/null 2>&1
        set_nonzero "Output 1"
        echo "audio-init: ES8388 OUT1/Headphone on (card $CARD, $CARD_ID)"
        ;;
    *rk809*|*rk817*)
        # 只选通路，不动音量：驱动 probe 时已把 dts 的 hp-volume / spk-volume 写进 codec
        # 寄存器（rk817->hp_volume，见 rk817_codec.c），而 amixer 的 "HP Output Gain"
        # 范围只有 0-3，量纲不同，在这里设反而会覆盖驱动的值。
        # 驱动默认 playback_path = OFF，不选通路就是"aplay 正常但耳机无声"。
        amixer -c "$CARD" sset "Playback Path" "HP" >/dev/null 2>&1
        path=$(amixer -c "$CARD" sget "Playback Path" 2>/dev/null | grep -oE 'Item[0-9]+' | head -1)
        vol=$(amixer -c "$CARD" sget "DAC Playback Volume" 2>/dev/null \
              | grep -oE 'Playback [0-9]+' | head -1)
        echo "audio-init: RK809 Playback Path=HP (card $CARD, $CARD_ID, $path, $vol)"
        ;;
    *)
        exit 0
        ;;
esac

exit 0
