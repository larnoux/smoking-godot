use super::{Checkpoint, Edge, Error, record_id};

pub(super) fn components(
    attributes: &mut [[i32; 4]],
    edges: &[Edge],
    check: &Checkpoint<'_>,
) -> Result<(usize, usize), Error> {
    let count = attributes.len();
    let mut parent: Vec<_> = (0..count).collect();
    for edge in edges {
        check.tick()?;
        let source = find(&mut parent, edge.source);
        let target = find(&mut parent, edge.target);
        if source != target {
            parent[source] = target;
        }
    }

    let mut roots = Vec::with_capacity(count);
    let mut sizes = vec![0; count];
    for point in 0..count {
        check.tick()?;
        let root = find(&mut parent, point);
        roots.push(root);
        sizes[root] += 1;
    }
    let mut ids = vec![0; count];
    let mut component_count = 0;
    let mut largest = 0;
    for (root, size) in sizes.into_iter().enumerate() {
        check.tick()?;
        if size != 0 {
            ids[root] = record_id(component_count)?;
            component_count += 1;
            largest = largest.max(size);
        }
    }
    for (attributes, root) in attributes.iter_mut().zip(roots) {
        check.tick()?;
        attributes[3] = ids[root];
    }
    Ok((component_count, largest))
}

fn find(parent: &mut [usize], mut node: usize) -> usize {
    while parent[node] != node {
        parent[node] = parent[parent[node]];
        node = parent[node];
    }
    node
}

pub(super) struct Directed {
    forward: Vec<Vec<usize>>,
    backward: Vec<Vec<usize>>,
}

impl Directed {
    pub(super) fn from_edges(
        count: usize,
        edges: &[Edge],
        removed: &[bool],
        check: &Checkpoint<'_>,
    ) -> Result<Self, Error> {
        let mut graph = Self {
            forward: vec![Vec::new(); count],
            backward: vec![Vec::new(); count],
        };
        for (edge, removed) in edges.iter().zip(removed) {
            check.tick()?;
            if *removed {
                continue;
            }
            graph.add(edge.source, edge.target);
            if edge.bidirectional() {
                graph.add(edge.target, edge.source);
            }
        }
        Ok(graph)
    }

    pub(super) fn add(&mut self, source: usize, target: usize) {
        self.forward[source].push(target);
        self.backward[target].push(source);
    }

    pub(super) fn strong_components(&self, check: &Checkpoint<'_>) -> Result<Vec<usize>, Error> {
        let finish = finishing_order(&self.forward, check)?;
        let mut labels = vec![usize::MAX; self.forward.len()];
        let mut stack = Vec::new();
        for root in finish.into_iter().rev() {
            check.tick()?;
            if labels[root] != usize::MAX {
                continue;
            }
            labels[root] = root;
            stack.push(root);
            while let Some(node) = stack.pop() {
                check.tick()?;
                for &child in &self.backward[node] {
                    check.tick()?;
                    if labels[child] == usize::MAX {
                        labels[child] = root;
                        stack.push(child);
                    }
                }
            }
        }
        Ok(labels)
    }

    pub(super) fn forward_reach(
        &self,
        starts: &[usize],
        check: &Checkpoint<'_>,
    ) -> Result<Vec<bool>, Error> {
        reached(&self.forward, starts, check)
    }

    pub(super) fn backward_reach(
        &self,
        starts: &[usize],
        check: &Checkpoint<'_>,
    ) -> Result<Vec<bool>, Error> {
        reached(&self.backward, starts, check)
    }
}

pub(super) fn largest_component(
    labels: &[usize],
    check: &Checkpoint<'_>,
) -> Result<Vec<usize>, Error> {
    let mut sizes = vec![0; labels.len()];
    for &label in labels {
        check.tick()?;
        sizes[label] += 1;
    }
    let mut best = None;
    let mut largest = 0;
    for &label in labels {
        check.tick()?;
        if sizes[label] > largest {
            largest = sizes[label];
            best = Some(label);
        }
    }
    let mut points = Vec::with_capacity(largest);
    for (point, &label) in labels.iter().enumerate() {
        check.tick()?;
        if Some(label) == best {
            points.push(point);
        }
    }
    Ok(points)
}

fn finishing_order(adjacency: &[Vec<usize>], check: &Checkpoint<'_>) -> Result<Vec<usize>, Error> {
    let mut seen = vec![false; adjacency.len()];
    let mut finish = Vec::with_capacity(adjacency.len());
    let mut stack = Vec::new();
    for root in 0..adjacency.len() {
        check.tick()?;
        if seen[root] {
            continue;
        }
        seen[root] = true;
        stack.push((root, adjacency[root].iter()));
        while let Some((node, children)) = stack.last_mut() {
            check.tick()?;
            if let Some(&child) = children.next() {
                if !seen[child] {
                    seen[child] = true;
                    stack.push((child, adjacency[child].iter()));
                }
            } else {
                finish.push(*node);
                stack.pop();
            }
        }
    }
    Ok(finish)
}

fn reached(
    adjacency: &[Vec<usize>],
    starts: &[usize],
    check: &Checkpoint<'_>,
) -> Result<Vec<bool>, Error> {
    let mut seen = vec![false; adjacency.len()];
    let mut stack = starts.to_vec();
    for &start in starts {
        check.tick()?;
        seen[start] = true;
    }
    while let Some(node) = stack.pop() {
        check.tick()?;
        for &child in &adjacency[node] {
            check.tick()?;
            if !seen[child] {
                seen[child] = true;
                stack.push(child);
            }
        }
    }
    Ok(seen)
}
