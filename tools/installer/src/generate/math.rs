pub(super) fn distance<const N: usize>(left: [f64; N], right: [f64; N]) -> f64 {
    norm(std::array::from_fn::<_, N, _>(|axis| {
        (left[axis] - right[axis]).abs()
    }))
}

pub(super) fn norm<const N: usize>(components: [f64; N]) -> f64 {
    let max = components
        .iter()
        .map(|value| value.abs())
        .fold(0.0_f64, f64::max);
    if max.is_infinite() {
        return max;
    }
    if components.iter().any(|value| value.is_nan()) {
        return f64::NAN;
    }
    if max == 0.0 || N < 2 {
        return max;
    }
    if max < f64::MIN_POSITIVE * 0.25 {
        return f64::MIN_POSITIVE * norm(components.map(|value| value / f64::MIN_POSITIVE));
    }
    let scale = normalization_factor(max);
    let mut total = 1.0;
    let mut square_error = 0.0;
    let mut sum_error = 0.0;
    for value in components {
        let scaled = value.abs() * scale;
        let square = scaled * scaled;
        square_error += scaled.mul_add(scaled, -square);
        let next = total + square;
        sum_error += (total - next) + square;
        total = next;
    }
    let length = (total - 1.0 + (square_error + sum_error)).sqrt();
    let square = -length * length;
    let residual = total + square;
    square_error += (-length).mul_add(length, -square);
    sum_error += (total - residual) + square;
    (length + (residual - 1.0 + (square_error + sum_error)) / (2.0 * length)) / scale
}

fn normalization_factor(max: f64) -> f64 {
    let prefix = max.to_bits().to_be_bytes();
    let biased = (u16::from_be_bytes([prefix[0], prefix[1]]) >> 4) & 0x07ff;
    let exponent = if biased == 0 {
        63 - i64::from(max.to_bits().leading_zeros()) - 1073
    } else {
        i64::from(biased) - 1022
    };
    let power = 1023 - exponent;
    if power > 0 {
        f64::from_bits(u64::try_from(power).unwrap_or_default() << 52)
    } else {
        f64::from_bits(1_u64 << (51 + power))
    }
}

pub(super) fn sum_products(left: [f64; 3], right: [f64; 3]) -> f64 {
    let mut sum: f64 = 0.0;
    let mut lost = 0.0;
    for (a, b) in left.into_iter().zip(right) {
        let product = a * b;
        let next = sum + product;
        lost += if sum.abs() >= product.abs() {
            (sum - next) + product
        } else {
            (product - next) + sum
        };
        sum = next;
    }
    if lost != 0.0 && lost.is_finite() {
        sum + lost
    } else {
        sum
    }
}

pub(super) fn round4(value: f64) -> f64 {
    format!("{value:.4}").parse::<f64>().unwrap_or(value)
}

#[cfg(test)]
mod tests {
    use super::{norm, round4};

    #[test]
    fn python_norm_bit_patterns() {
        assert_eq!(norm([0.4, 0.7, 2.0]).to_bits(), 0x4001_4047_3b87_a36f);
        assert_eq!(norm([1.0, 1.0]).to_bits(), 0x3ff6_a09e_667f_3bcd);
        assert_eq!(
            norm([f64::from_bits(1 << 48), f64::from_bits(1 << 49)]).to_bits(),
            0x0002_3c6e_f372_fe95
        );
        assert_eq!(
            norm([2.015_062_3e101, 5.563_874_6e97, 7.921_783_5e100]).to_bits(),
            0x54f8_bf6e_b83b_08ea
        );
    }

    #[test]
    fn python_decimal_rounding_uses_the_binary_input() {
        assert_eq!(round4(-0.000_05).to_bits(), 0xbf1a_36e2_eb1c_432d);
        assert_eq!(round4(0.000_15).to_bits(), 0x3f1a_36e2_eb1c_432d);
        assert_eq!(round4(1.234_45).to_bits(), 0x3ff3_c083_126e_978d);
    }
}
