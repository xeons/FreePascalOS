# Games

<!-- summary: libcards (vector cards, card backs, the felt table), Solitaire, Blackjack, Checkers -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

The table games are native applications in the Start menu's Programs >
Games folder (`Category = Games` in each `program.info`). Their art is
drawn by our own code: no images, no sounds, and no product's look.

## libcards

`userland/lib/cards` builds `libcards.so`, shared by Solitaire and Blackjack
(Checkers uses only its random numbers). It links over libcontrols.

- **Cards.Random** is a seeded xorshift64* generator (`SeedRandom`,
  `RandomBelow`, `ClockSeed`), so a deal is the same for the same seed.
- **Cards.Deck**: `TCard` is 0..51 (suit × 13 + rank − 1); `NewDecks(n)`,
  a Fisher–Yates `ShuffleCards`, names ("queen of hearts") and codes ("QH",
  "10S") for logs and tests.
- **Cards.PipLayout** gives each number card's pip places as fractions of
  the card's inner area, and whether a pip is upside down.
- **Cards.RankGlyphs** draws the corner indices as stroked vector glyphs
  (A, 2–10, J, Q, K) rather than from a font, so they scale with the card.
  **Cards.Pips** draws the four suit shapes as cubic paths.
  **Cards.VectorPen** fills and strokes them through a place/scale/turn
  transform (canvas coordinates for shapes, surface coordinates for
  paints).
- **Cards.Faces**: ivory paper with a soft gradient and an edge; indices in
  two corners; pips for 2–10; a large pip in a ring for an ace. Court cards
  get a tinted framed panel split by a diagonal with mirrored emblems: a
  crown (king), a tiara (queen) or a shield (jack) in a gold gradient, each
  with the suit's pip. These are our own designs and are not portraits.
- **Cards.Backs**: six patterns (lattice, scales, stars, harlequin,
  sunburst, dots). Each is drawn on a layer and masked to the inner rounded
  rectangle, with an accent rim. `ChooseCardBack` (Cards.BackDialog) is the
  shared dialog that picks one: a 3 × 2 grid of swatches with arrows,
  Space, a click or a double click.
- **Cards.Images** keeps faces and backs as surfaces for the current card
  width, so painting a table is just blits. It also draws shadows, empty
  slots (plain, redeal, foundation "A", no redeal) and selection marks.
- **Cards.Geometry**: a card's height is 1.4 × its width. It also fits
  cards to columns, and `TCardFlight` gives eased glides for cards that
  move. **Cards.Dragging** is the press, move-past-threshold, drag state
  machine.
- **Cards.Table** (`TCardTable`) is a focusable control with the felt
  gradient. It has a 16 ms animation timer (`StartAnimation`,
  `AnimationFrame`), shadowed table text and dark rounded badges, and its
  subclasses paint in `PaintTable`.

## Solitaire

`solitaire [-s SEED]` (userland/apps/solitaire) is Klondike.

- **Solitaire.Game** holds the piles. Pile 0 is the stock, 1 the waste,
  2–5 the foundations and 6–12 the tableau. Draw one or three. A move is
  checked by `CanMove` (foundations go up by suit from the ace; columns go
  down in alternating colours; only a king goes into an empty column), and
  the card beneath is turned over automatically.
  - Standard scoring: +5 waste to column, +10 to a foundation, +5 for
    turning a card over, −15 from a foundation, and −100 (draw one) or −20
    (draw three) for turning the waste back.
    The score never goes below 0. Timed games lose 2 points every 10
    seconds and get a bonus of 700000 ÷ seconds on a win of 30 s or more.
  - Vegas scoring: −$52 to play and +$5 for each card home. The waste can
    be turned back 0 times (draw one) or twice (draw three). A cumulative
    Vegas total is optional.
  - Undo keeps whole snapshots. Their dynamic arrays are deep-copied,
    because a record copy shares them.
- **Solitaire.Hints** prefers a foundation move, then a column move that
  uncovers a card, then waste to a column, then a draw.
- **Solitaire.Layout** places the piles for the window size and squeezes
  a long column to fit. **Solitaire.Board** handles play:
  - Pointer: drag a card or run and drop it on the pile it overlaps most
    where it may go. Double click sends a card to its foundation; the
    right button sends every card that can go.
  - Keyboard: the arrows move a cursor; Space or Enter picks up and puts
    down; F sends a card home; Escape puts it back.
  - Animation: cards glide; with Auto finish on, the game finishes by
    itself once every card is face up. A win throws the cards up from the
    foundations with gravity (Solitaire.Fountain).
- Menus: Game has New Game (F2), Undo (Ctrl+Z), Hint (H), Draw (D), Auto
  Play (A), Options (F5: draw, scoring, timed, cumulative Vegas, auto
  finish, status bar), Card Back, Statistics and Exit. Help has How to
  Play (F1) and About.
- The status bar shows the score or Vegas money, the time and the moves.
  Settings are in group `Solitaire`.

## Blackjack

`blackjack [-s SEED]` (userland/apps/blackjack) is one player against the
dealer.

- **Blackjack.Hands** works out totals: an ace counts 11 when that does
  not bust, which makes the hand soft. A natural is two cards to 21 on a
  hand that was not split. It also has "Soft 17", "Blackjack" and "Bust"
  for display, and money text. Money is kept in cents.
- **Blackjack.Shoe** holds 1, 2, 4, 6 or 8 decks with a cut card 75% in.
  The shoe is shuffled before the next round once the cut card is out.
  `Arrange` stacks known cards on top, for tests.
- **Blackjack.Round** (`TBlackjackTable`) runs the phases Betting →
  Insurance (when the dealer's up card is an ace) → Player → Dealer →
  Settled.
  - The dealer peeks under an ace or a ten. A dealer blackjack ends the
    round; a player's blackjack pushes against it and otherwise pays 3:2.
    Insurance costs half the bet and pays 2:1.
  - The player may double on any two cards, after a split too. A split
    needs two cards of equal value and allows up to four hands. Split aces
    get one card each, and 21 after a split is not a blackjack.
  - The dealer draws to 17. Whether the dealer hits soft 17 is an option.
    When every hand busts, the dealer draws nothing.
- **Blackjack.TableView** deals the cards one at a time, gliding from the
  shoe in dealing order, with the hole card face down until it is turned.
  It shows each hand's total, its stake as vector chips, and its result
  badge. The rules are printed on the felt; the round's net result takes
  their place when it ends.
- **Blackjack.MainWindow** shows a row of buttons for the moment:
  - Between rounds: chips +$5, +$25, +$100, +$500 (keys 1–4), Clear
    (Backspace) and Deal (Enter).
  - When the dealer shows an ace: Insurance (I) and No Insurance (N).
  - During the player's turn: Hit (H), Stand (S), Double (D) and Split
    (P).

  The Game menu has the decks in the shoe, Dealer Hits Soft 17, Card
  Back, Statistics and Reset Bankroll. The bankroll ($1,000 to start) is
  saved after every round in group `Blackjack`. An empty bankroll is
  refilled.

## Checkers

`checkers [-s SEED]` (userland/apps/checkers) plays American checkers.

- **Checkers.Rules**: an 8 × 8 board where the playable squares have
  Row + Column odd. Black starts on rows 0–2 and moves first; squares are
  numbered 1–32 for move text ("11-15", "22x15x6").
  - `GenerateMoves` makes captures compulsory, and a jump must go on while
    it can (a recursive extension).
  - Men move and capture forward only; kings go both ways. Reaching the far
    row crowns a man and ends the move.
  - A side with no moves loses. 80 plies with no capture and no man moving
    is a draw.
- **Checkers.Search**: negamax with alpha-beta. A capture quiescence
  search stops horizon blunders. The evaluation counts material (a king
  is worth 1.5 men), advancement, the centre and the back row.
  - Levels Beginner, Easy, Medium, Hard and Expert search to depths 1, 2,
    4, 6 and 10, using iterative deepening under a budget of 400000
    positions.
  - The two lowest levels add score noise, so they make human mistakes.
    Ties are broken at random.
- **Checkers.Game** keeps the move list. Undo against the computer goes
  back to the person's last turn, and Hint searches to depth 6.
- **Checkers.BoardView** draws cream and green squares in a dark frame.
  Pieces are gradient discs with an inner rim and a gold crown for a king.
  The last move is tinted, and a hint is highlighted.
  - Pointer: click a piece and then a destination (or each landing of a
    multi-jump), or drag it there. A click on a piece that cannot move
    rings the pieces that can.
  - Keyboard: the arrows, Space or Enter, and Escape.
  - Moves glide hop by hop, and taken pieces vanish as they are jumped.
    Against the computer the person's side is at the bottom.
- Menus: Game has New Game (F2), Undo (Ctrl+Z), Hint (H), Opponent
  (computer or two players), Difficulty, Play As (Black or Red), Show
  Legal Moves, Statistics and Exit. Help has Rules (F1) and About.
  Settings, including wins, losses and draws, are in group `Checkers`.

## Testing

- `make games-test` (tools/GamesTest) checks on the host:
  - the deck, the shuffle, the pip layouts and flights;
  - Solitaire's deal, draw three and turning the waste back, Vegas limits,
    undo, and six games played by the hints, with every pile checked well
    formed at each step;
  - Checkers' opening moves, compulsory and multi-jumps, men versus kings,
    crowning ending a move, the end of a game, the search taking the
    larger capture, and undo against the computer;
  - Blackjack's totals and money text, the shoe's cut card, and arranged
    rounds: blackjack 3:2, dealer blackjack, insurance, soft 17 both ways,
    doubling, busting, splitting eights and aces, and pairs of tens.
- The coretest starts each game under the display server and checks what
  it prints first: Solitaire's stock of 24, Checkers' 7 opening moves and
  Blackjack's table line.
- The icons app-solitaire, app-blackjack and app-checkers are drawn in
  `userland/data/icons/iconkit/tablegames.py`.
