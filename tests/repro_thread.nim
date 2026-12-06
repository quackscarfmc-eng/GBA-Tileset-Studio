import std/atomics

type
  Msg = object
    ok: bool
    text: string

  Job = object
    stage: int32
    chan: ptr Channel[Msg]

proc worker(job: ptr Job) {.thread.} =
  job[].stage = 1'i32
  job[].chan[].send(Msg(ok: true, text: "done"))

var
  chan: Channel[Msg]
  job: Job

proc main =
  chan.open()
  job = Job(stage: 0, chan: addr chan)
  var t: Thread[ptr Job]
  createThread(t, worker, addr job)
  while true:
    let r = chan.tryRecv()
    if r.dataAvailable:
      echo "got: ", r.msg.text
      break
  joinThread(t)
  chan.close()

main()
