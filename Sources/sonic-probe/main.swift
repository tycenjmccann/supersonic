// sonic-probe: a live check of the Nova Sonic voice stream alone, and of the
// vision call. It needs an AWS sign-in with access to Amazon Bedrock; it
// plays no sound and uses no microphone (speech comes from a WAV file, the
// reply is saved to one).
//
//   sonic-probe --wav <file> [--text "..."] [--renew-after <seconds>]
//               [--barge <file>] [--drop] [--idle <seconds>] [--out <reply.wav>]
//               [--renew-by <seconds>] [--hold-tool] [--then "..."]
//               [--region <name>] [--profile <name>] [--voice <id>] [--model <id>] [--all-events]
//   sonic-probe vision --image <jpeg> (--ask "<question>" | --point "<target>")
//               [--model <id>] [--frame x,y,w,h] [--repeat <n>] [--region <name>] [--profile <name>]
//   sonic-probe voices [--only a,b] [--also c,d] [--region <name>]     each voice id against the service
//   sonic-probe check [--region <name>] [--profile <name>]
//
// Test speech:  say -o x.aiff "What is the weather in Seattle?"
//               afconvert -f WAVE -d LEI16@24000 -c 1 x.aiff x.wav
import Foundation
import SonicKit
import SuperSonicTypes

setvbuf(stdout, nil, _IOLBF, 0)  // a line at a time, also when piped to a file

var arguments = Arguments(Array(CommandLine.arguments.dropFirst()))
let status: Int32
switch arguments.command {
case "vision": status = await VisionProbe.run(&arguments)
case "video": status = await VideoProbe.run(&arguments)
case "check": status = await SignInProbe.run(&arguments)
case "voices": status = await VoicesProbe.run(&arguments)
case "help":
    print(Arguments.usage)
    status = 0
default: status = await VoiceProbe.run(&arguments)
}
exit(status)
