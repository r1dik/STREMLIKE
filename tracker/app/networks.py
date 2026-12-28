"""TV networks people type as a category: "Discovery Channel", "90s Nick".

TMDB knows which network a show was made for, but only by number, and it can't
be asked for a network by name. The numbers here are all the networks with that
name on TMDB's own network list (tv_network_ids, December 28, 2026). Several
countries have a Discovery or a Nickelodeon, each with its own number, so TMDB
is asked where each one is from and only the right country's is used. Add new
ones from that list, never from memory: a wrong number means another network's
shows.

Many names are also ordinary words. "Food" and "history" stay themes (the
network is "food network", "history channel"), and names like "Discovery",
"Fox" or "Bravo" only mean the network when nothing else was typed with them.
"""

from __future__ import annotations

import asyncio
import re
import unicodedata
from dataclasses import dataclass
from typing import Any, Awaitable, Callable

import httpx


@dataclass(frozen=True)
class Network:
    name: str
    ids: tuple[int, ...]  # every one with this name, in any country
    typed: tuple[str, ...] = ()  # other ways to type it, always this network
    alone: tuple[str, ...] = ()  # ordinary words too: only when typed by themselves
    sure: bool = True  # False: the name itself is an ordinary word
    country: str = "US"


NETWORKS = (
    # Network television
    Network("ABC", (2,)),
    Network("CBS", (16,)),
    Network("NBC", (6, 2462, 9603)),
    Network("FOX", (19, 303, 961, 6088, 8003), ("fox tv",), alone=("fox",), sure=False),
    Network("The CW", (71,), ("cw",)),
    Network("PBS", (14,)),
    Network("The WB", (21,), ("wb",)),
    Network("UPN", (40, 8709)),
    Network("BBC America", (493,)),
    Network("Telemundo", (193,)),
    Network("Univision", (28, 2447)),
    Network("ION Television", (293,), ("ion tv",)),
    Network("MeTV", (3037,)),
    # Discovery, home and history
    Network("Discovery Channel", (64, 106, 1079, 2087, 2692, 3045, 3900, 3953, 6903, 7903, 9562, 9743, 9889),
            ("discovery tv",), alone=("discovery",)),
    Network("TLC", (84, 2829, 3571, 5659, 6363, 7859), ("the learning channel",)),
    Network("Animal Planet", (91, 2781, 3627, 9752)),
    Network("History", (65, 2360, 2382, 3541, 5433, 7429, 9729), ("history channel", "history network"), sure=False),
    Network("National Geographic", (43, 799, 1756, 1825, 3355, 6031, 6638, 6748, 6750, 8388), ("nat geo", "natgeo",
            "nat geo tv")),
    Network("Nat Geo Wild", (1043, 7923, 8293, 8395), ("natgeo wild",)),
    Network("Investigation Discovery", (244, 4562, 9751), ("id channel",)),
    Network("Science Channel", (226,), ("discovery science",)),
    Network("Food Network", (143, 2793, 4638, 5452, 5545), ("food channel", "foodnetwork")),
    Network("Cooking Channel", (802,)),
    Network("HGTV", (210, 7442, 9649), ("home and garden television",)),
    Network("DIY Network", (625,), ("diy channel",)),
    Network("Magnolia Network", (4519,)),
    Network("Travel Channel", (209, 9755), ("travel network",)),
    Network("MotorTrend", (2444, 5260), ("motor trend", "motortrend tv")),
    Network("Velocity", (435,), ("velocity channel", "velocity network"), sure=False),
    Network("Speed", (257, 732), ("speed channel", "speed network"), sure=False),
    Network("Military Channel", (372,), ("american heroes channel",)),
    Network("Smithsonian Channel", (658, 4862, 4982), ("smithsonian",)),
    Network("Destination America", (530,)),
    Network("Discovery Life", (670,)),
    Network("Discovery Health", (10,)),
    Network("The Weather Channel", (306,), ("weather channel",)),
    Network("Outdoor Channel", (752,)),
    # Entertainment
    Network("A&E", (129, 2639, 3688, 5202, 7401), ("ae", "aetv")),
    Network("AMC", (174,)),
    Network("FX", (88, 1641, 5628)),
    Network("FXX", (1035,)),
    Network("TNT", (41, 1191, 8114)),
    Network("TBS", (68, 160, 5012, 8545)),
    Network("USA Network", (30, 9345)),
    Network("Syfy", (77, 3701, 6914), ("sci fi channel", "scifi channel", "syfy channel")),
    Network("Comedy Central", (47, 278, 1087, 1226, 2178, 2436, 2988, 3082, 4535, 5847, 6168, 8882)),
    Network("Paramount Network", (2076, 2604, 6101)),
    Network("Spike", (55, 1735), ("spike tv",), alone=("spike",), sure=False),
    Network("truTV", (364,), ("tru tv",)),
    Network("Court TV", (4138,)),
    Network("TV Land", (397,), ("tvland",)),
    Network("Game Show Network", (63,), ("gsn",)),
    Network("Bravo", (74, 312, 485), ("bravo tv",), alone=("bravo",), sure=False),
    Network("E!", (76, 7136, 7419), ("e channel", "e network", "e entertainment", "e entertainment television"), alone=("e",),
            sure=False),
    Network("Lifetime", (34, 2974, 6595), ("lifetime tv", "lifetime television"), alone=("lifetime",), sure=False),
    Network("Hallmark Channel", (384,), alone=("hallmark",)),
    Network("Oxygen", (132,), ("oxygen tv",), alone=("oxygen",), sure=False),
    Network("OWN", (827, 4466), ("own network", "oprah winfrey network", "oprah network"), sure=False),
    Network("WE tv", (448,), ("we television",)),
    Network("IFC", (124, 672)),
    Network("SundanceTV", (270,), ("sundance tv", "sundance channel")),
    Network("FYI", (1080,), ("fyi channel", "fyi network", "fyi tv"), sure=False),
    Network("MTV", (33, 488, 867, 2972)),
    Network("MTV2", (17,), ("mtv 2",)),
    Network("VH1", (158, 2803), ("vh 1",)),
    Network("BET", (24,), ("bet tv",), alone=("bet",), sure=False),
    Network("CMT", (85, 377)),
    Network("Fuse", (113,), ("fuse tv", "fuse channel", "fuse network"), sure=False),
    Network("Pop", (462, 516, 6242), ("pop tv", "pop channel", "pop network"), sure=False),
    Network("Logo", (62,), ("logo tv", "logo channel", "logo network"), sure=False),
    Network("G4", (164, 231, 2102), ("g4 tv", "g4techtv")),
    Network("TechTV", (2101,), ("tech tv",)),
    Network("Reelz", (367, 8282), ("reelzchannel",)),
    Network("Viceland", (1339, 3706, 8980), ("vice tv",)),
    Network("ESPN", (29, 2540, 6829)),
    Network("CNN", (59,)),
    Network("CNBC", (175,)),
    Network("AXS TV", (206,)),
    Network("HBO", (49, 1590, 3308, 8102)),
    Network("Showtime", (67,)),
    Network("Starz", (318,)),
    Network("Cinemax", (359, 6161)),
    Network("MGM+", (922, 6219, 8522), ("epix",)),
    # Kids and teens
    Network("Cartoon Network", (56, 217, 1232, 4945, 6033, 6206, 6315, 6869, 8971), ("cn", "cartoonnetwork")),
    Network("Adult Swim", (80, 5629, 6929, 8233), ("adultswim",)),
    Network("Boomerang", (523, 5459, 5817, 8130, 8727, 9683), ("boomerang tv",), alone=("boomerang",), sure=False),
    Network("Nickelodeon", (13, 286, 416, 474, 775, 2314, 4015, 8053, 8960), ("nick tv",), alone=("nick",)),
    Network("Nick Jr.", (35, 594, 2315, 8532), ("nick junior", "nickelodeon junior", "nickjr")),
    Network("Nick at Nite", (259,), ("nick at night",)),
    Network("Nicktoons", (224,), ("nick toons",)),
    Network("TeenNick", (234, 4734), ("teen nick",)),
    Network("Disney Channel", (54, 515, 539, 730, 835, 1385, 1996, 2327, 2534, 2897, 3408, 3874, 4006, 4350, 4426,
            6005, 7482, 7616)),
    Network("Disney XD", (44, 2324, 2326, 5137, 6244, 6463, 6752)),
    Network("Disney Junior", (281, 2325, 2771, 5526, 5611, 7293), ("disney jr",)),
    Network("Playhouse Disney", (2991,)),
    Network("Toon Disney", (142,)),
    Network("Fox Kids", (2446, 2686, 4522, 5996, 9879)),
    Network("Kids' WB", (8383,), ("wb kids",)),
    Network("PBS Kids", (122, 9757)),
    Network("Discovery Kids", (22, 2630, 6622, 9428)),
    Network("Hub Network", (518,), ("the hub",)),
    Network("Discovery Family", (1287,)),
    Network("Universal Kids", (2133,)),
    Network("Qubo", (431,)),
    Network("Freeform", (1267,), ("freeform tv",), alone=("freeform",), sure=False),
    Network("ABC Family", (75, 7687)),
    Network("Fox Family", (8486,)),
    # Streaming services' own shows
    Network("Netflix", (213,)),
    Network("Hulu", (453, 1772)),
    Network("Prime Video", (1024,), ("amazon prime video", "amazon prime"), alone=("amazon",)),
    Network("Disney+", (2739,)),
    Network("Apple TV+", (2552,), ("apple tv", "apple plus")),
    Network("HBO Max", (3186, 7869, 8304)),
    Network("Peacock", (3353,), ("peacock tv",), alone=("peacock",), sure=False),
    Network("Paramount+", (4330, 5506, 5511, 5567, 6100, 6183, 6318, 6445, 8757)),
    Network("CBS All Access", (1709,)),
    Network("Discovery+", (4353, 4440, 4462, 4741, 4784, 4883, 4983, 5192, 5408, 5431, 5470, 6026, 6966)),
    Network("Crunchyroll", (1112,)),
    Network("Shudder", (2949, 9278), ("shudder tv",), alone=("shudder",), sure=False),
    Network("Tubi", (5187,), ("tubi tv",)),
    # Britain and Canada
    Network("BBC One", (4,), ("bbc", "bbc 1"), country="GB"),
    Network("BBC Two", (332,), ("bbc 2",), country="GB"),
    Network("BBC Three", (3,), ("bbc 3",), country="GB"),
    Network("BBC Four", (100,), ("bbc 4",), country="GB"),
    Network("ITV", (9,), ("itv1",), country="GB"),
    Network("Channel 4", (26,), ("channel four",), country="GB"),
    Network("Channel 5", (6277, 8346, 8950, 8951), ("channel five",), country="GB"),
    Network("Sky One", (214, 1431, 5059), ("sky 1",), country="GB"),
    Network("CBC", (23, 201, 2548), country="CA"),
    Network("CTV", (110, 403, 2909, 9284), country="CA"),
    Network("Teletoon", (83,), country="CA"),
    Network("YTV", (46, 569), country="CA"),
)


def words(text: str) -> list[str]:
    t = unicodedata.normalize("NFKD", text.lower())
    t = "".join(c for c in t if not unicodedata.combining(c)).replace("'", "").replace("\u2019", "")
    return re.findall(r"[a-z0-9]+", t.replace("+", " plus ").replace("&", " and "))


_SURE: dict[tuple[str, ...], Network] = {}
_ALONE: dict[tuple[str, ...], Network] = {}
for _n in NETWORKS:
    for _t in ((_n.name,) if _n.sure else ()) + _n.typed:
        _SURE[tuple(words(_t))] = _n
    for _t in _n.alone:
        _ALONE[tuple(words(_t))] = _n
_LONGEST = max(map(len, (*_SURE, *_ALONE)))

_SUFFIX = {"channel", "network"}  # "HBO channel", "Fox network"
# What may stand next to an ordinary word that's a network when it's alone.
_BESIDE = {"the", "a", "on", "from", "by", "of", "and", "or", "all", "my", "best", "good", "tv", "television", "show", "shows",
           "series", "cartoon", "cartoons", "comedy", "comedies", "drama", "dramas", "sitcom", "sitcoms", "reality",
           "documentary", "documentaries", "docuseries"}


def take(text: str) -> tuple[list[Network], str]:
    """(the networks named in the text, the text without them)."""
    left = words(text)
    found: list[Network] = []

    def look(names: dict[tuple[str, ...], Network], suffix: bool) -> None:
        i = 0
        while i < len(left):
            for n in range(min(_LONGEST, len(left) - i), 0, -1):
                hit = names.get(tuple(left[i:i + n]))
                after = left[i + n:i + n + 1]
                if hit is None or (suffix and not (after and after[0] in _SUFFIX)):
                    continue
                if after and after[0] in _SUFFIX:
                    n += 1
                if hit not in found:
                    found.append(hit)
                del left[i:i + n]
                break
            else:
                i += 1

    look(_SURE, False)
    look(_ALONE, True)
    rest = [w for w in left if w not in _BESIDE]
    if tuple(rest) in _ALONE:
        look(_ALONE, False)
    return (found, " ".join(left)) if found else ([], text)


_from: dict[int, str | None] = {}  # number -> country, None: TMDB took it off


async def numbers(network: Network, ask: Callable[[str], Awaitable[dict[str, Any]]]) -> list[int]:
    """The network's own numbers: the ones TMDB says are from its country."""
    async def look(i: int) -> None:
        if i in _from:
            return
        try:
            _from[i] = str((await ask(f"/network/{i}")).get("origin_country") or "").upper()
        except httpx.HTTPStatusError as e:
            if e.response.status_code != 404:
                raise
            _from[i] = None

    await asyncio.gather(*(look(i) for i in network.ids))
    for country in (network.country, ""):  # streaming services may have none
        if own := [i for i in network.ids if _from[i] == country]:
            return own
    # The only one in the world with this name can't be mixed up.
    return [i for i in network.ids if len(network.ids) == 1 and _from[i] is not None]
