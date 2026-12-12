# Changelog

All notable changes to this project will be documented in this file.

## [v0.3.0] - 2026-12-18

### Added
- Added option to keep the last run info until the first checkpoint is reached
- Added button to details window for setting the entry as comparison target
- Added comparison target for best laps run and session best laps run
- Added setting to toggle real time updates of the current CP
- Added option to show the comparison target of unreached CPs in the current run table
- Added options to set background and font colors for all windows

### Changed
- Changed display player name of custom entries to the actual player who drove the referenced run
- Improved table headers of the leaderboard, details window and current run (removed background, show name column name on hover, use icons of global position history)
- Improved structure of details window
- Moved settings for current run columns into plugin menu
- Improved icons in the plugin menu

### Fixed
- Fixed last run and session best not being displayed if they are too slow for the leaderboard
- Fixed records too slow for the leaderboard are not considered for fastest copium
- Fixed details tooltip not showing after closing the details window for the same entry
- Fixed details tooltip always triggers update for render data
- Fixed statistics window not respecting settings in initial load (e.g. always showing window header)
- Fixed number of global records showing 987654321
- Fixed details window not closing when leaving a map
- Fixed null pointer access when enabling statistics
- Guarded tests behind developer mode
- Fixed name conflict of `Tests` namespace
- Fixed methods not declared as `const`

## [v0.2.1] - 2026-10-04

### Changed
- Improved performance of the current run table
- Improved toggling of PB ghost

### Fixed
- Fixed multi laps are not shown in the current run info
- Fixed initialization of sorted checkpoints for multi lap maps
- Improved detection of reaching the finish
- Fixed compiler warnings
- Fixed order of entries with equal times
- Fixed current session filter
- Fixed leaderboard not updating when changing zones
- Fixed global position history not being loaded 

## [v0.2.0] - 2026-09-12

### Added
- Added support for ghosts and replays
- Added support for zones
- Added statistics window for the current run
- Added statistics about number of runs and time spent on the map
- Added history of global position
- Added options to limit the number of displayed beaten/unbeaten medals
- Added deletion of entries
- Added staring of entries
- Added column for local rank percentage
- Added checkpoint times for custom times
- Improved customizability (font site, background transparency)
- Improved settings structure
- Improved icons and column names

### Fixed
- Removed MLHook from optional dependencies as MLFeedRaceData requires it
- Fixed color of speed delta
- Fixed value of the TimeSinceColumn
- Changed project branding to LocalRecords

## [v0.1.0] - 2026-07-04

### Added
- Initial release of Local Leaderboard.
- Added support for race leaderboard display and local plugin packaging.
- Included dependencies: `MLFeedRaceData`, `NadeoServices`.
- Optional integrations for `ChampionMedals`, `WarriorMedals`, `mapinfo`, and `MLHook`.
