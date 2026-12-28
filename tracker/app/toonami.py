"""The shows of Cartoon Network's original Toonami block (1997-2008), for the
ready-made Toonami channel.

Which shows: Wikipedia's list of programs broadcast by Toonami. Left out are
the ones that only ran online (Reactor, Toonami Jetstream) and one-episode
specials. Ids: MyAnimeList for anime (turned into the Kitsu ids metadata
addons use), IMDb for the rest, looked up on those sites one by one.

The order is the channel's order: the first ones air from 4 PM.
"""

from __future__ import annotations


def _anime(name: str, *mal: int, exact: bool = False, dub_title: bool = False) -> dict:
    """[mal]: its seasons, in order. exact: never fall back to its IMDb id,
    because shows that look alike share one there. dub_title: it goes by its
    English version's name, so a stream that doesn't say its language is fine."""
    return {"name": name, "mal": list(mal), "exact": exact, "anime": not dub_title}


def _show(name: str, imdb: str, season: int | None = None, anime: bool = False) -> dict:
    return {"name": name, "imdb": imdb, "season": season, "anime": anime}


SHOWS: list[dict] = [
    _anime("Dragon Ball Z", 813, exact=True),
    _anime("Sailor Moon", 530, 740, 532, 1239),  # through SuperS, as it aired
    _anime("Gundam Wing", 90, exact=True),
    _anime("Tenchi Muyo!", 539, 540, exact=True),  # the first two OVA series
    _anime("The Big O", 567),
    _anime("Outlaw Star", 400),
    _anime("YuYu Hakusho", 392),
    _anime("Zoids: Chaotic Century", 763, exact=True),  # Zoids (1999)
    _anime("Rurouni Kenshin", 45, exact=True),  # the 1996 series
    _show("Samurai Jack", "tt0278238"),
    _anime("Cardcaptors", 232),
    _anime("Naruto", 20, exact=True),
    _anime("Yu-Gi-Oh!", 481, exact=True),  # Duel Monsters
    _show("Teen Titans", "tt0343314"),
    _anime("Dragon Ball", 223, exact=True),
    _show("Batman Beyond", "tt0147746"),
    _anime("G Gundam", 96, exact=True),
    _anime("Zoids: New Century Zero", 764, exact=True),
    _show("Justice League", "tt0275137"),
    _anime("Ronin Warriors", 1264),
    _show("ThunderCats", "tt0088631"),  # 1985
    _show("Voltron", "tt0086824"),  # Defender of the Universe, 1984
    _show("Robotech", "tt0088595"),
    _anime("Tenchi Universe", 696, exact=True),
    _show("Batman: The Animated Series", "tt0103359"),
    _anime("One Piece", 21, exact=True),
    _anime("Gundam: The 08th MS Team", 81, exact=True),
    _show("Superman: The Animated Series", "tt0115378"),
    _anime("Blue Submarine No. 6", 1051),
    _anime("Dragon Ball GT", 225, exact=True),
    _show("Star Wars: Clone Wars", "tt0361243"),  # 2003
    _anime("Mobile Suit Gundam", 80, exact=True),
    _show("Megas XLR", "tt0361201"),
    _anime("Zatch Bell!", 250),
    _anime("Tenchi in Tokyo", 538, exact=True),
    _show("ReBoot", "tt0108903"),
    _anime("Rave Master", 246),
    _anime("Gundam 0080", 82, exact=True),
    _show("Justice League Unlimited", "tt6025022"),
    _anime(".hack//SIGN", 48),
    _anime("Gundam SEED", 93, exact=True),
    _anime("Duel Masters", 1685, exact=True),
    _show("The Real Adventures of Jonny Quest", "tt0115226"),
    _anime("Transformers: Armada", 1675, exact=True, dub_title=True),
    _anime("Astro Boy", 971, exact=True),  # 2003
    _show("Cyborg 009", "tt0372650", anime=True),  # 2001
    _show("G-Force: Guardians of Space", "tt0302109"),
    _anime("IGPX", 3270, exact=True, dub_title=True),
    _show("Beast Wars: Transformers", "tt0115108"),
    _anime("Hamtaro", 508),
    _show("He-Man and the Masters of the Universe", "tt0331744"),  # 2002
    _anime("SD Gundam Force", 2391, exact=True),
    _show("The Powerpuff Girls", "tt0175058"),  # 1998
    _anime("Transformers: Energon", 927, exact=True, dub_title=True),
    _show("Jackie Chan Adventures", "tt0259141"),
    _show("G.I. Joe: A Real American Hero", "tt0086719"),
    _anime("Bobobo-bo Bo-bobo", 1050),
    _show("Transformers: Cybertron", "tt0472252"),
    _anime("Yu-Gi-Oh! GX", 482, exact=True),
    _show("The Batman", "tt0398417"),  # 2004
    _anime("D.I.C.E.", 2285, dub_title=True),
    _anime("MÄR", 738),
    _show("Ben 10: Alien Force", "tt1192169"),
    _anime("The Prince of Tennis", 22, exact=True),
    _anime("Blue Dragon", 2142, exact=True),
    _show("Pokémon: Battle Frontier", "tt0168366", season=9, anime=False),
    _show("Pokémon Chronicles", "tt1294022"),
    _show("Fantastic Four: World's Greatest Heroes", "tt0830298"),
    _show("Storm Hawks", "tt1043820"),
]
