# Audio device names for the Audio section. Used on every MTR, whatever the client or make.
#
# Each name is a wildcard, tested against the device name as Sound settings shows it,
# for example "Speakers (USB Audio Device)" or "Echo Cancelling Speakerphone (QSC ...)".
#
#   Output          the room speaker output. Renamed Room Audio Output, volume 60, default device.
#   Input           the room microphone input. Renamed Room Mics, volume 100, default communications device.
#   Content         the content capture input. Renamed Content Capture Input, volume 100, default device.
#   OutputFallback  generic names, used only when no Output or Input name above is found.
#   InputFallback   Put a name here when Windows shows the device under a name any USB sound
#                   device could have, so it never wins over a real speakerphone.
#
# Every output and input that is not matched is disabled, so a device that must stay
# on has to be listed here. Nothing is changed when no room speaker or microphone is found.
#
# "(USB Audio Device)" is the Turtle AV Dante USB adapter (USB VID_0D8C PID_3469), seen on
# a test MTR. HD-CONV-USB is the Crestron HD-CONV-USB-260 HDMI to USB converter.
@{
    Output         = @('Echo Cancelling Speakerphone*', 'DSP*')
    Input          = @('Echo Cancelling Speakerphone*', 'DSP*')
    Content        = @('*Tap HDMI Capture*', '*Yealink Capture*', '*mTouch*', '*HDMI Capture*', '*HD-CONV-USB*')
    OutputFallback = @('*(USB Audio Device)')
    InputFallback  = @('*(USB Audio Device)')
}
