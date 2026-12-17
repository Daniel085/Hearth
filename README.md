# 🏠 Hearth

> A thoughtful iOS companion for nurturing meaningful relationships

## Overview

Hearth is a privacy-first iOS application designed to help you maintain and strengthen relationships with the people who matter most. Inspired by the attentive personal assistants of the 1950s, Hearth provides gentle, contextual reminders to stay connected—without the noise and overwhelm of modern social media.

## The Vision

In an age of constant notifications and social media pressure, Hearth takes a different approach:

- **Intentional, not reactive**: You come to Hearth to launch your communications, rather than being interrupted by notifications
- **Privacy-first**: All data processing happens on-device using Core ML. No cloud infrastructure, no data collection
- **Relationship-focused**: Uses your contacts, calendar and (optionally) your Mac's message and call history to understand your meaningful connections
- **Thoughtfully proactive**: Gentle reminders delivered with the warmth and consideration of a personal assistant

## Key Features

### Initial Setup
- **Contacts and LinkedIn**: Add people from Contacts, by name, or from your LinkedIn data export, with suggestions from endorsements, recommendations and shared employers
- **Hearth Spark (Mac)**: Suggests who you're closest to from who you message, call and email, worked out entirely on your Mac and AirDropped to your iPhone
- **Updates from your Mac (optional)**: Hearth Spark can keep "Last noted" current in the background, sharing only the day of last contact, end-to-end encrypted through iCloud Drive
- **Family**: Partners, children and anniversaries, kept on each person's Apple Contacts card

### The Launchpad
- **Contextual Cards**: See who needs attention and why (time since last contact, upcoming birthdays, established patterns)
- **Smart Reminders**: "Sarah's birthday is Thursday—perhaps send flowers?"
- **Location Awareness**: "You haven't visited Joe's Coffee in 3 months—you're nearby now"
- **Direct Actions**: Launch calls, texts, emails, or calendar invites directly from Hearth

### Privacy & Intelligence
- All processing happens on-device using Core ML
- No external servers or cloud infrastructure
- Full control over permissions and data usage
- Optional iCloud sync for multi-device (data remains encrypted and private)

## Technology Stack

- **Language**: Swift
- **UI Framework**: SwiftUI
- **Core Frameworks**:
  - Core Data (local storage)
  - Contacts (people, family and dates)
  - EventKit (calendar integration)
  - Core Location (place tracking)
  - BackgroundTasks (silent data processing)

## Design Philosophy

Hearth embodies the ethos of a 1950s personal assistant:
- Thoughtful and proactive, never intrusive
- Focused on human connection, not metrics
- Respectful of your time and attention
- Private and trustworthy

## Current Status

🔬 **Prototype Phase** - iOS app on TestFlight; Hearth Spark (Mac companion) in `mac/HearthSpark`. The earlier photo-scanning feature was removed in November 2026.

- [Data Model & Relationship Scoring](./docs/data-model.md)
- [Interactive Storyboards](./docs/hearth-storyboards.html) — the original intended experience (predates removing photos)
- [Hearth Spark: what it reads, sends and keeps](./docs/hearth-spark-privacy.md)
- Archived photo research, kept for reference: [Vision findings](./docs/vision-findings.md), [the Photos People album](./docs/people-album-access.md), [Core ML face models](./docs/core-ml-comparison.md)
- [Backlog](./docs/backlog.md) — ideas not yet scheduled, such as family birthdays and due dates

## Roadmap

- [x] Core data model design
- [x] SwiftUI Launchpad interface
- [x] Contacts, LinkedIn and Hearth Spark imports
- [x] Family details on contact cards
- [x] TestFlight
- [ ] Background processing setup
- [ ] Beta testing with real users
- [ ] App Store submission

## Contributing

This project is in early conceptual stages. If you're interested in contributing or have ideas to share, feel free to open an issue or reach out!

## License

To be determined

---

**Note**: Hearth is a concept application currently in the design phase. The storyboards represent the intended user experience and feature set.
