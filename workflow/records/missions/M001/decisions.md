# Decisions

- "ABI: arm64-v8a only (owner)."
- "D1 keep built-in online lyrics. D2 Cast sender stays; DLNA server is removed with Link. D3 streaming service podcast links stop opening. D4 artist concerts removed. D5 manual lyrics translation editor stays; podcast transcript translation removed. D6 device transfer stays without conversion. D7 CSV import removed (the wishlist decision is replaced by D19). D8 reorganize files stays. D9 external player button and mode removed. D10 text/plain sharing only for local search and podcast feeds."
- "D11 remote config, announcements and donate on the upstream host removed (owner)."
- "D12 Music Recognition removed (owner)."
- "D13 no user-data preservation: the app is unreleased and unrelated to Mornye (owner)."
- "D14 install Flutter 3.50.4 before the first task (owner)."
- "D15 keep only the lyrics-related developer links; the Apple lyrics proxy (api.zarz.moe/apple-music) and lyrics.zarz.moe stay; other upstream links are removed (owner)."
- "D16 the update checker stays and reads the releases of github.com/AMWolfstein/Sistrum. The owner will later rename this repository from SistrumA to Sistrum and make beta1 its main branch, so that address is the app repository itself. CONFIRMED BY APPROVING THIS PLAN: all releases of the repository are offered, with no per-release check that the tag is on main. No update is offered until a release with a version above the app version is published. The repository that holds the name Sistrum today must be renamed or removed by the owner before the rename; neither action is part of this mission."
- "D17 standing owner approval: guard reports for deleting or reducing tests of removed features may be approved after the independent reviewer confirms they cover only removed behaviour. Tests of retained behaviour are not covered."
- "D18 the owner pre-approved deleting the 36 MB encrypted Discord archive in R1, including its large-file guard report (msg 1b808e7e)."
- "D19 the wishlist feature and its database table are removed (owner, msg 45e76f22)."
- "D20 every retained database starts at schema version 1 (owner, msg 45e76f22)."
