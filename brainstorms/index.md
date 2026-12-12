# brainstorms/: Überlegungen und Pläne

Hier entsteht die Denkarbeit, bevor gebaut wird.

- Ein Dokument je Vorhaben: `brainstorms/<thema>.md`. Der Skill `grilling` schreibt seine Fragen und Ihre Antworten hierher.
- Übergaben zwischen Sitzungen liegen in `brainstorms/sessions/` (Skill `session-handoff`).
- `brainstorms/tageslog/` sammelt je Tag kurze Zusammenfassungen der Claude-Code-Sessions: Der Hook `session-flush.sh` hängt sie am Sessionende und vor dem Verdichten an, der Skill `reflect` überträgt Dauerhaftes daraus ins Wiki, der Ordner wird committed, und Secrets ersetzt der Hook vorher durch `[ENTFERNT]`.
- Vertrauliches gehört nach `brainstorms/private/`. Diesen Ordner lädt Git nie hoch.
