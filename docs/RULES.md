# 29: rules this game implements

Sources: knightscave.com/how-to-play-29 (the owner's reference, wins on conflicts) and pagat.com/jass/29.html
(fills gaps). 29 varies by region, so contested rules are house-rule switches with the default shown.

## Fixed rules
- 4 players, two partnerships, partners opposite. The human is South, partner North.
- 32 cards: 7 to A in four suits. Rank in every suit, high to low: J 9 A 10 K Q 8 7.
- Points: J 3, 9 2, A 1, 10 1, K Q 8 7 0. Total 28.
- Deal, bidding and play go counter-clockwise, starting at the dealer's right. The deal passes the same way.
- Deal 4 cards each, bid, choose trump, (double / redouble), deal 4 more each, play 8 tricks.
- Bids run from 16 to 28. The highest bidder picks trump in secret; an indicator card lies face down.
- Follow suit if you can. If you cannot, you may play anything, or first ask for trump to be revealed.
- Until the reveal, trump cards have no power: the highest card of the led suit wins.
- The reveal takes effect in the current trick. Trumps played earlier in that trick count as trumps.
- After asking, you must play a trump in that trick if you hold one.
- The bidder, when unable to follow, may reveal their own trump, and must then play a trump if they hold one.
- The trick winner leads the next trick.
- Bidding side reaches its target: +1 game point. Otherwise -1. The other side's score does not move.
- First side to +6 wins the match; a side at -6 loses it. Shown with a red six and a black six.

## Marriage (K+Q of trump)
- Needs: trump revealed, both cards still in one hand, and that side has won a trick at or after the reveal.
- Bidding side: target -4, never below 16. Defenders: target +4, never above 28.

## Redeal without score
- All four pass.
- A player has no point cards in the full 8-card hand.
- One player holds all four jacks.
- One side holds no trumps between its two hands.
- Trump was never revealed by the end of the hand.

## House rules (Settings)
| Rule | Default | Alternatives |
| --- | --- | --- |
| Last trick +1 (total 29) | off | on: the highest bid becomes 29 |
| Equal bids | an earlier bidder may match ("mine") | must always raise |
| All pass | redeal | dealer is forced to 16 |
| Double / redouble | on (2 / 4 points) | off |
| Seventh card as trump | on | off |
| Joker: no trump | off | on |
| Reverse (7 high, J low) | off | on |
| Single hand | off | on: alone against two, no trump |
| Single-hand stake | 6 game points | 3 game points via core settings |
| Under half the bid | off | on: loss counts double |
| Asking for trump | optional | compulsory |

Seventh card: the bidder's 7th dealt card sets trump. It stays out of their playable hand until trump is revealed.

When single hand is enabled, players may declare after all eight cards are dealt. The declarer leads against the two opponents while their partner sits out. A sweep of all eight tricks earns the stake. As soon as either defender wins a trick, the hand ends and the declarer's side loses the stake. The usual match thresholds apply. A hand with all four jacks is still dealt again, also when single hand is on (owner, 2026-12-26).

## AI fairness
An AI sees only its own cards, the public play and, for the bidder, its own trump. It never reads hidden hands.
