// Draws module grids into luma frames. Both crates' tests include this file.

#[derive(Clone, Copy)]
struct Code {
    modules: &'static str,
    centre: (f64, f64),
    scale: f64,
    degrees: f64,
    /// Foreshortening per module along each axis of the code.
    tilt: (f64, f64),
}

fn code(modules: &'static str, centre: (f64, f64), scale: f64) -> Code {
    Code {
        modules,
        centre,
        scale,
        degrees: 0.0,
        tilt: (0.0, 0.0),
    }
}

/// Renders the codes on a light frame, sampling each pixel 3x3.
fn render(width: usize, height: usize, codes: &[Code]) -> Vec<u8> {
    let mut frame = vec![220u8; width * height];
    for code in codes {
        let rows: Vec<&[u8]> = code.modules.lines().map(str::as_bytes).collect();
        let half = rows.len() as f64 / 2.0;
        let (sin, cos) = code.degrees.to_radians().sin_cos();
        for y in 0..height {
            for x in 0..width {
                let mut dark = 0;
                for sample in 0..9 {
                    let px = x as f64 + (f64::from(sample % 3) + 0.5) / 3.0 - code.centre.0;
                    let py = y as f64 + (f64::from(sample / 3) + 0.5) / 3.0 - code.centre.1;
                    let u = (px * cos + py * sin) / code.scale;
                    let v = (py * cos - px * sin) / code.scale;
                    let depth = 1.0 - code.tilt.0 * u - code.tilt.1 * v;
                    let (column, row) = (u / depth + half, v / depth + half);
                    if column >= 0.0
                        && row >= 0.0
                        && rows.get(row as usize).and_then(|r| r.get(column as usize))
                            == Some(&b'1')
                    {
                        dark += 1;
                    }
                }
                if dark > 0 {
                    frame[y * width + x] = 220 - (190 * dark / 9) as u8;
                }
            }
        }
    }
    frame
}
