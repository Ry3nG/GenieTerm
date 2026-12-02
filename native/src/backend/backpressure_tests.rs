// Copyright 2026, GenieTerm. Apache-2.0.

use super::*;

type Reply = mpsc::Sender<(u64, Result<Admission>)>;

fn transport() -> Result<(InputOrder, Mutex<Writer>, Frames, Reply)> {
    let (socket, peer) = UnixStream::pair()?;
    peer.set_read_timeout(Some(Duration::from_secs(2)))?;
    let (send, replies) = mpsc::channel();
    Ok((
        InputOrder {
            seq: 0,
            request_id: 0,
            replies,
        },
        Mutex::new(Writer {
            job: "test-job".into(),
            socket,
        }),
        Frames {
            socket: BufReader::new(peer),
            bytes: Vec::new(),
        },
        send,
    ))
}

fn reply(frames: &mut Frames, send: &Reply, error: &str) -> Result<Value> {
    let frame = frames.next()?;
    let id = frame["reqid"]
        .as_str()
        .unwrap()
        .strip_prefix("input-")
        .unwrap()
        .parse()?;
    send.send((id, input_admission(&json!({"error": error}))))?;
    Ok(frame)
}

const FULL: &str = "queue is full, cannot accept new items, cap: 1000";

#[test]
fn queue_full_retries_same_chunk_and_sequence_before_next_input() -> Result<()> {
    let (mut input, writer, mut peer, ack) = transport()?;
    let client = thread::spawn(move || -> Result<()> {
        input.submit(&writer, json!({"inputdata64":"YQ=="}))?;
        input.submit(&writer, json!({"inputdata64":"Yg=="}))
    });
    let first = reply(&mut peer, &ack, FULL)?;
    let second = reply(&mut peer, &ack, FULL)?;
    let third = reply(&mut peer, &ack, "")?;
    assert_eq!(first["data"]["seqnum"], 1);
    assert_eq!(first["data"], second["data"]);
    assert_eq!(second["data"], third["data"]);
    assert_ne!(first["reqid"], second["reqid"]);
    assert_ne!(second["reqid"], third["reqid"]);
    let next = reply(&mut peer, &ack, "")?;
    assert_eq!(next["data"]["seqnum"], 2);
    assert_eq!(next["data"]["inputdata64"], "Yg==");
    client.join().unwrap()
}

#[test]
fn ambiguous_errors_are_fatal_and_close_cancels_retries() -> Result<()> {
    for error in ["ReorderQueue is closed, cannot queue new item", FULL] {
        let (mut input, writer, mut peer, ack) = transport()?;
        let client = thread::spawn(move || input.submit(&writer, json!({"inputdata64":"YQ=="})));
        reply(&mut peer, &ack, error)?;
        drop(ack);
        let message = client.join().unwrap().unwrap_err().to_string();
        if error == FULL {
            assert!(message.contains("disconnected"));
        } else {
            assert!(message.contains(error));
        }
        assert!(peer.next().is_err());
    }
    Ok(())
}
