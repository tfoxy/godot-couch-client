use std::sync::Barrier;
use std::thread;

use super::*;

#[test]
fn two_games_that_first_use_a_folder_at_once_get_the_same_identifier() {
    let folder = std::env::current_exe()
        .unwrap()
        .with_file_name(format!("host-identity-{}", std::process::id()));
    for round in 0..200 {
        let _ = fs::remove_dir_all(&folder);
        fs::create_dir_all(&folder).unwrap();
        let barrier = Barrier::new(2);
        let first_use = || {
            barrier.wait();
            load(&folder).unwrap()
        };
        let ids = thread::scope(|scope| {
            let other = scope.spawn(first_use);
            [first_use(), other.join().unwrap()]
        });
        let kept = read(&folder.join(FILE)).unwrap();
        assert_eq!(ids, [kept.clone(), kept], "round {round}");
        let files: Vec<_> = fs::read_dir(&folder)
            .unwrap()
            .map(|entry| entry.unwrap().file_name())
            .collect();
        assert_eq!(files, [FILE], "round {round}");
    }
    fs::remove_dir_all(&folder).unwrap();
}
