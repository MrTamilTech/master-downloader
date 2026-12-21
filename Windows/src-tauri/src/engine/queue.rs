//! The order of the downloads that wait. A place is the time it was added until someone moves it.
use super::manager::Manager;
use crate::model::*;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Move { Up, Down, Next }

impl std::str::FromStr for Move {
    type Err = String;
    fn from_str(s: &str) -> Result<Move, String> {
        match s {
            "up" => Ok(Move::Up),
            "down" => Ok(Move::Down),
            "next" => Ok(Move::Next),
            _ => Err("to must be up, down or next".into()),
        }
    }
}

pub fn place(j: &Job) -> f64 { j.queue_order.unwrap_or(j.created_at as f64) }

/// Ids of the waiting downloads, the next one first. `jobs` is newest first, like the manager keeps them.
pub fn waiting(jobs: &[Job]) -> Vec<String> {
    let mut q: Vec<&Job> = jobs.iter().rev().filter(|j| j.status == JobStatus::Queued).collect();
    q.sort_by(|a, b| place(a).total_cmp(&place(b))); // stable: links added in the same moment keep their order
    q.into_iter().map(|j| j.id.clone()).collect()
}

/// The new order. Several picked ones keep theirs.
pub fn moved(mut q: Vec<String>, ids: &[String], to: Move) -> Vec<String> {
    match to {
        Move::Up => for i in 1..q.len() {
            if ids.contains(&q[i]) && !ids.contains(&q[i - 1]) { q.swap(i, i - 1) }
        },
        Move::Down => for i in (0..q.len().saturating_sub(1)).rev() {
            if ids.contains(&q[i]) && !ids.contains(&q[i + 1]) { q.swap(i, i + 1) }
        },
        Move::Next => q.sort_by_key(|id| !ids.contains(id)),
    }
    q
}

impl Manager {
    pub fn move_in_queue(&self, ids: &[String], to: Move) {
        self.reorder(|jobs| {
            let old = waiting(jobs);
            let new = moved(old.clone(), ids, to);
            if new == old {
                return vec![];
            }
            // Close together from the first one's place, so what is added later still comes after them.
            let start = jobs.iter().filter(|j| j.status == JobStatus::Queued).map(place).fold(f64::INFINITY, f64::min);
            new.into_iter().enumerate().map(|(i, id)| (id, start + i as f64 * 0.01)).collect()
        });
    }
}
