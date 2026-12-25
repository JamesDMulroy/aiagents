## Purpose

A closing stage finishes one piece of work by pushing it or verifying it. The close script first writes a ticket in the closing folder. It then asks one worker agent to run exactly one command: the close script with `-Step push` or `-Step verify` and the ticket path. The agent follows the ticket and reports the result to the lead.

## The request file

When the agent must use a hidden-process runner, the close script also writes a request file. The file has four fields: `executable`, `arguments`, `working_directory`, and `evidence_directory`. The agent passes this same request file to the hidden-process runner so the command runs without opening a window.

## The evidence folder

The hidden-process runner writes `stdout.txt`, `stderr.txt`, and `receipt.json` into the evidence folder named by the request. The agent does not write these evidence files. An empty evidence folder means the command never ran. In that case, the agent is told to pass the same request file to the runner one more time before reporting the result.

## Receipts

The stage command itself writes the receipt file. Its first line starts with `PUSHED` or `VERIFIED` and includes the commit id. The agent never writes the receipt file. The lead can use the receipt and the other evidence files to confirm what happened.

## When a stage fails

If one route fails, the next route is tried. The event is written to the events log in the closing folder, so the lead can follow the attempts. A ticket that no route can finish is marked `stuck` for the lead. The agent should report that state with the evidence and event details; it should not invent a successful receipt or claim that the stage completed.
