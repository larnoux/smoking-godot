const MIN_SLOTS: usize = 8;
const EMPTY: usize = usize::MAX;
const LINEAR_PROBES: usize = 9;
const PERTURB_SHIFT: usize = 5;

pub(super) struct PythonBrushOrder {
    small: [usize; MIN_SLOTS],
    large: Vec<usize>,
    count: usize,
}

impl PythonBrushOrder {
    pub(super) fn new() -> Self {
        Self {
            small: [EMPTY; MIN_SLOTS],
            large: Vec::new(),
            count: 0,
        }
    }

    pub(super) fn add(&mut self, brush: usize) {
        let slots: &mut [usize] = if self.large.is_empty() {
            &mut self.small
        } else {
            &mut self.large
        };
        let slot = probe(slots, brush);
        if slots[slot] == brush {
            return;
        }
        slots[slot] = brush;
        self.count += 1;
        if self.count * 5 >= (slots.len() - 1) * 3 {
            self.grow();
        }
    }

    pub(super) fn iter(&self) -> impl Iterator<Item = usize> + '_ {
        let slots: &[usize] = if self.large.is_empty() {
            &self.small
        } else {
            &self.large
        };
        slots.iter().copied().filter(|&brush| brush != EMPTY)
    }

    fn grow(&mut self) {
        let multiplier = if self.count > 50_000 { 2 } else { 4 };
        let size = (self.count * multiplier + 1).next_power_of_two();
        let mut new_slots = vec![EMPTY; size];
        for brush in self.iter() {
            let slot = probe(&new_slots, brush);
            new_slots[slot] = brush;
        }
        self.large = new_slots;
    }
}

fn probe(slots: &[usize], brush: usize) -> usize {
    let mask = slots.len() - 1;
    let mut index = brush & mask;
    let mut perturb = brush;
    loop {
        let window = if index + LINEAR_PROBES <= mask {
            LINEAR_PROBES
        } else {
            0
        };
        if let Some(offset) = slots[index..=index + window]
            .iter()
            .position(|&entry| entry == EMPTY || entry == brush)
        {
            return index + offset;
        }
        perturb >>= PERTURB_SHIFT;
        index = index.wrapping_mul(5).wrapping_add(1).wrapping_add(perturb) & mask;
    }
}
