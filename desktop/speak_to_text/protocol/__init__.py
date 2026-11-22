"""SpeakToText binary wire protocol package."""

from .frame_codec import FrameCodec, FrameCodecError, PayloadTooLargeError, UnknownMsgTypeError
from .messages import (
    AudioStartPayload,
    AuthOKPayload,
    AuthPayload,
    ErrorPayload,
    MsgType,
    PairingQRPayload,
    PresetSummary,
    ProtocolConstants,
    ProtocolFrame,
    SyncConfigPayload,
    TextAIDeltaPayload,
    TextFinalPayload,
    TextPartialPayload,
    decode_json_payload,
    encode_json_payload,
)

__all__ = [
    "AudioStartPayload",
    "AuthOKPayload",
    "AuthPayload",
    "ErrorPayload",
    "FrameCodec",
    "FrameCodecError",
    "MsgType",
    "PairingQRPayload",
    "PayloadTooLargeError",
    "PresetSummary",
    "ProtocolConstants",
    "ProtocolFrame",
    "SyncConfigPayload",
    "TextAIDeltaPayload",
    "TextFinalPayload",
    "TextPartialPayload",
    "UnknownMsgTypeError",
    "decode_json_payload",
    "encode_json_payload",
]
