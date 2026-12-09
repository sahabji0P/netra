-- Synthetic Antigravity conversation database (real gen_metadata + steps
-- table shapes, synthetic UUIDs and token counts).
-- One gemini-2.5-pro generation: 1,000 input / 500 output tokens.
CREATE TABLE steps (
    idx integer PRIMARY KEY,
    step_type integer NOT NULL DEFAULT 0,
    status integer NOT NULL DEFAULT 0,
    has_subtrajectory numeric NOT NULL DEFAULT false,
    metadata blob
);
CREATE TABLE gen_metadata (
    idx integer PRIMARY KEY,
    data blob,
    size integer NOT NULL DEFAULT 0
);
CREATE TABLE trajectory_metadata_blob (
    idx integer PRIMARY KEY,
    data blob
);
INSERT INTO steps (idx, metadata)
VALUES (0, X'0A0808C0C39FD5061000622430303030303030302D303030302D343030302D383030302D303030303030303030303031');
INSERT INTO gen_metadata (idx, data, size)
VALUES (0, X'0A19220610E80718F4039A010E67656D696E692D322E352D70726F222430303030303030302D303030302D343030302D383030302D303030303030303030303031', 65);
INSERT INTO trajectory_metadata_blob (idx, data)
VALUES (0, X'120808C0C39FD5061000');
