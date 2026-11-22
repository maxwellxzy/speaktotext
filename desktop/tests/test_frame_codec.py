"""Byte-level FrameCodec & ProtocolMessages tests matching docs/protocol.md and Mac FrameCodecTests."""

from __future__ import annotations

import struct

import pytest

from speak_to_text.protocol import (
    AudioStartPayload,
    AuthOKPayload,
    AuthPayload,
    ClientTextFinalPayload,
    ClientTextPartialPayload,
    ClientTextStartPayload,
    FrameCodec,
    MsgType,
    PairingQRPayload,
    PayloadTooLargeError,
    PresetSummary,
    ProtocolConstants,
    SyncConfigPayload,
    TextAIDeltaPayload,
    TextFinalPayload,
    TextPartialPayload,
    UnknownMsgTypeError,
    decode_json_payload,
)


def test_encode_wire_format_big_endian_vector() -> None:
    pcm = bytes([0x01, 0x02, 0x03, 0x04])
    encoded = FrameCodec.encode(MsgType.AUDIO_PCM, pcm)

    assert len(encoded) == 7 + 4
    assert encoded[0] == 0x53  # 'S'
    assert encoded[1] == 0x54  # 'T'
    assert encoded[2] == 0x04  # AUDIO_PCM
    assert encoded[3:7] == bytes([0x00, 0x00, 0x00, 0x04])
    assert encoded[7:] == pcm


def test_coalesced_and_byte_by_byte_fragmented_decode() -> None:
    auth = AuthPayload(token="abc", device="Pixel 9", transport="wifi")
    f1 = FrameCodec.encode_json(MsgType.AUTH, auth)
    f2 = FrameCodec.encode(MsgType.AUDIO_PCM, b"\x2A" * 640)
    f3 = FrameCodec.encode(MsgType.AUDIO_END, b"")
    combined = f1 + f2 + f3

    codec_all = FrameCodec()
    decoded_all = codec_all.append(combined)
    assert len(decoded_all) == 3
    assert decoded_all[0].msg_type == MsgType.AUTH
    assert decode_json_payload(decoded_all[0].payload, AuthPayload) == auth
    assert decoded_all[1].msg_type == MsgType.AUDIO_PCM
    assert len(decoded_all[1].payload) == 640
    assert decoded_all[2].msg_type == MsgType.AUDIO_END
    assert decoded_all[2].payload == b""
    assert codec_all.buffered_byte_count == 0

    codec_stream = FrameCodec()
    collected = []
    for idx in range(len(combined)):
        collected.extend(codec_stream.append(combined[idx : idx + 1]))
    assert collected == decoded_all
    assert codec_stream.buffered_byte_count == 0


def test_resync_after_corrupted_prefix_bytes() -> None:
    valid = FrameCodec.encode(MsgType.HEARTBEAT, bytes([1, 2, 3, 4, 5, 6, 7, 8]))
    noisy = bytes([0xFF, 0x00, 0x53, 0x99, 0x12]) + valid

    codec = FrameCodec()
    frames = codec.append(noisy)
    assert len(frames) == 1
    assert frames[0].msg_type == MsgType.HEARTBEAT
    assert frames[0].payload == bytes([1, 2, 3, 4, 5, 6, 7, 8])


def test_reject_oversized_frame_on_encode_and_decode() -> None:
    oversized = b"\x00" * (ProtocolConstants.MAX_PAYLOAD_SIZE + 1)
    with pytest.raises(PayloadTooLargeError):
        FrameCodec.encode(MsgType.AUDIO_PCM, oversized)

    bad_header = struct.pack(">2sBI", b"ST", MsgType.AUDIO_PCM, 5 * 1024 * 1024)
    codec = FrameCodec()
    with pytest.raises(PayloadTooLargeError):
        codec.append(bad_header)


def test_unknown_msg_type_throws_and_recovers() -> None:
    raw = bytes([0x53, 0x54, 0xEE, 0, 0, 0, 1, 0x41])
    codec = FrameCodec()
    with pytest.raises(UnknownMsgTypeError):
        codec.append(raw)

    next_frames = codec.append(FrameCodec.encode(MsgType.AUDIO_CANCEL))
    assert [f.msg_type for f in next_frames] == [MsgType.AUDIO_CANCEL]


def test_protocol_json_compatibility_with_optional_noise_fields() -> None:
    # Without noiseMode / voiceprintEnrolled (v1 Android/Mac baseline)
    legacy_auth_ok = (
        b'{"speechMode":"zh_to_zh","liveInject":true,"aiEnabled":false,'
        b'"activePresetId":"typo","presets":[{"id":"typo","name":"\xe4\xbb\x85\xe6\x9f\xa5\xe9\x94\x99\xe5\xad\x97","isBuiltin":true}]}'
    )
    decoded_legacy = decode_json_payload(legacy_auth_ok, AuthOKPayload)
    assert decoded_legacy.noiseMode is None
    assert decoded_legacy.voiceprintEnrolled is None
    assert decoded_legacy.presets == [PresetSummary(id="typo", name="仅查错字", isBuiltin=True)]

    # With Phase 3 noiseMode / voiceprintEnrolled
    modern = AuthOKPayload(
        speechMode="zh_to_en",
        liveInject=True,
        aiEnabled=True,
        activePresetId="bullets",
        presets=[PresetSummary(id="bullets", name="总结为 1、2、3 点", isBuiltin=True)],
        noiseMode="personal",
        voiceprintEnrolled=True,
    )
    frame = FrameCodec.encode_json(MsgType.AUTH_OK, modern)
    parsed = FrameCodec().append(frame)[0]
    assert decode_json_payload(parsed.payload, AuthOKPayload) == modern

    # Check other message payloads roundtrip cleanly
    assert decode_json_payload(
        FrameCodec.encode_json(MsgType.AUDIO_START, AudioStartPayload(presetId="typo", noiseMode="general"))[7:],
        AudioStartPayload,
    ).noiseMode == "general"
    assert decode_json_payload(
        FrameCodec.encode_json(MsgType.TEXT_PARTIAL, TextPartialPayload("a", "b", "c", 12))[7:],
        TextPartialPayload,
    ).latencyMs == 12
    assert decode_json_payload(
        FrameCodec.encode_json(MsgType.TEXT_AI_DELTA, TextAIDeltaPayload("hi", "typo"))[7:],
        TextAIDeltaPayload,
    ).presetName == "typo"
    assert decode_json_payload(
        FrameCodec.encode_json(MsgType.TEXT_FINAL, TextFinalPayload("raw", "tr", "fin", True, 55))[7:],
        TextFinalPayload,
    ).totalMs == 55
    assert decode_json_payload(
        FrameCodec.encode_json(MsgType.SYNC_CONFIG, SyncConfigPayload(noiseMode="off"))[7:],
        SyncConfigPayload,
    ).noiseMode == "off"
    qr = PairingQRPayload(v=1, name="Win11", host="192.168.1.5", port=19876, token="")
    assert qr.to_dict()["port"] == 19876


def test_client_text_frames_0x30_0x31_0x32_roundtrip() -> None:
    f_start = FrameCodec.encode_json(
        MsgType.CLIENT_TEXT_START,
        ClientTextStartPayload(
            speechMode="zh_to_zh",
            liveInject=True,
            aiEnabled=False,
            presetId="typo",
            source="ios_speech_analyzer",
        ),
    )
    assert f_start[0:3] == bytes([0x53, 0x54, 0x30])

    f_partial = FrameCodec.encode_json(
        MsgType.CLIENT_TEXT_PARTIAL,
        ClientTextPartialPayload(committed="今天", volatile="言辞"),
    )
    assert f_partial[0:3] == bytes([0x53, 0x54, 0x31])

    f_final = FrameCodec.encode_json(
        MsgType.CLIENT_TEXT_FINAL,
        ClientTextFinalPayload(text="今天延迟很低。"),
    )
    assert f_final[0:3] == bytes([0x53, 0x54, 0x32])

    codec = FrameCodec()
    decoded = codec.append(f_start + f_partial + f_final)
    assert [f.msg_type for f in decoded] == [
        MsgType.CLIENT_TEXT_START,
        MsgType.CLIENT_TEXT_PARTIAL,
        MsgType.CLIENT_TEXT_FINAL,
    ]
    assert decode_json_payload(decoded[0].payload, ClientTextStartPayload).source == "ios_speech_analyzer"
    p = decode_json_payload(decoded[1].payload, ClientTextPartialPayload)
    assert p.full_text == "今天言辞"
    assert decode_json_payload(decoded[2].payload, ClientTextFinalPayload).text == "今天延迟很低。"
