//! RFC 4648 base64, decoding only: an ID token's payload and the images in the CLIs' session files.

/// `text` in the alphabet that ends in `last`, `+/` or for the URL-safe one `-_`, with or without trailing `=`; `None` for any other character or an impossible length.
pub(crate) fn decode(text: &str, last: [u8; 2]) -> Option<Vec<u8>> {
    let text = text.trim_end_matches('=');
    if text.len() % 4 == 1 {
        return None;
    }
    let mut out = Vec::with_capacity(text.len() / 4 * 3 + 2);
    let mut acc: u32 = 0;
    let mut bits = 0;
    for byte in text.bytes() {
        let sextet = match byte {
            b'A'..=b'Z' => byte - b'A',
            b'a'..=b'z' => byte - b'a' + 26,
            b'0'..=b'9' => byte - b'0' + 52,
            b if b == last[0] => 62,
            b if b == last[1] => 63,
            _ => return None,
        };
        acc = (acc << 6) | u32::from(sextet);
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push((acc >> bits).to_le_bytes()[0]);
            acc &= (1 << bits) - 1;
        }
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_length_decodes_and_the_other_alphabet_is_refused() {
        for (text, bytes) in [
            ("", &b""[..]),
            ("Zg==", b"f"),
            ("Zg", b"f"),
            ("Zm8=", b"fo"),
            ("Zm9v", b"foo"),
            ("Zm9vYg==", b"foob"),
            ("Zm9vYmFy", b"foobar"),
        ] {
            for last in [*b"+/", *b"-_"] {
                assert_eq!(decode(text, last).as_deref(), Some(bytes), "{text:?}");
            }
        }
        assert_eq!(decode("-_8", *b"-_").unwrap(), [0xfb, 0xff]);
        assert_eq!(decode("+/8", *b"+/").unwrap(), [0xfb, 0xff]);
        for bad in ["Zm9vY", "Zm+v", "Zm/v", "Zm9v YQ", "Zm9v\n"] {
            assert_eq!(decode(bad, *b"-_"), None, "{bad:?}");
        }
        assert_eq!(decode("Zm-v", *b"+/"), None);
    }
}
