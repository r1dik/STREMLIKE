import asyncio

import httpx
import pytest

from app import browse, networks
from tests.test_lists import AUTH, c, sites  # noqa: F401 (fixtures)


def named(text):
    on, left = networks.take(text)
    return [n.name for n in on], left


# Who's who on the made-up TMDB below: 64 is Discovery in the US, and so on.
AMERICAN = {64, 13, 49, 67, 80}
FROM = {106: "GB", 286: "DE", 1590: "BR"}


@pytest.fixture
def world(sites, monkeypatch):  # noqa: F811
    """TMDB also knows networks and where they're from (every other one is
    from Mexico). Returns the numbers asked for."""
    looked = []
    real = browse._tmdb

    async def tmdb(key, path, q=None):
        if path.startswith("/network/"):
            i = int(path.rsplit("/", 1)[1])
            looked.append(i)
            if i == 474:  # taken off TMDB
                raise httpx.HTTPStatusError("", request=httpx.Request("GET", "https://api.themoviedb.org"), response=httpx.Response(404))
            return {"id": i, "origin_country": "US" if i in AMERICAN else FROM.get(i, "MX")}
        return await real(key, path, q)
    monkeypatch.setattr(browse, "_tmdb", tmdb)
    networks._from.clear()
    yield looked
    networks._from.clear()


def test_every_network_can_be_typed_and_none_are_mixed_up():
    seen: dict[int, str] = {}
    typed: dict[tuple, str] = {}
    for n in networks.NETWORKS:
        assert n.ids and all(isinstance(i, int) for i in n.ids), n.name
        for i in n.ids:
            assert i not in seen, f"{n.name} and {seen.get(i)} have the same number"
            seen[i] = n.name
        for t in (*((n.name,) if n.sure else ()), *n.typed, *n.alone):
            w = tuple(networks.words(t))
            assert w and w not in typed, f"{t}: {n.name} and {typed.get(w)}"
            typed[w] = n.name
            assert named(t)[0] == [n.name], t
        assert n.sure or n.typed or n.alone, n.name


@pytest.mark.parametrize("text, name", [
    ("Discovery Channel", "Discovery Channel"), ("the discovery channel", "Discovery Channel"), ("Discovery", "Discovery Channel"),
    ("discovery shows", "Discovery Channel"), ("Nick", "Nickelodeon"), ("nickelodeon channel", "Nickelodeon"),
    ("CN", "Cartoon Network"), ("cartoon network", "Cartoon Network"), ("adultswim", "Adult Swim"), ("HGTV", "HGTV"),
    ("history channel", "History"), ("food network", "Food Network"), ("Travel Channel", "Travel Channel"),
    ("fox network", "FOX"), ("Fox", "FOX"), ("A&E", "A&E"), ("E!", "E!"), ("Disney+", "Disney+"), ("disney channel", "Disney Channel"),
    ("TV Land", "TV Land"), ("sci-fi channel", "Syfy"), ("Kids' WB", "Kids' WB"), ("nat geo", "National Geographic"),
])
def test_the_names_people_type(text, name):
    assert named(text)[0] == [name]


@pytest.mark.parametrize("text", [
    "history", "food shows", "travel", "science documentaries", "cooking anime", "fox spirit anime", "space discovery movies",
    "saint nick movies", "bravo two zero", "cartoon", "comedy", "disney movies", "heist shows", "kids", "western",
    "lifetime of regret", "history tv shows", "my own tv shows", "time travel anime", "superhero shows", "80s action movies", "music", "",
])
def test_ordinary_categories_stay_what_they_were(text):
    assert named(text) == ([], text)


def test_a_network_with_other_words():
    assert named("cartoon network and nickelodeon")[0] == ["Cartoon Network", "Nickelodeon"]
    assert named("discovery channel survival shows") == (["Discovery Channel"], "survival shows")
    assert named("tlc and discovery")[0] == ["TLC", "Discovery Channel"]


def test_discovery_channel_makes_a_list_of_its_shows(c, sites, world):  # noqa: F811
    r = c.get("/categories?q=Discovery Channel", headers=AUTH).json()
    assert [i["name"] for i in r["shows"]] == ["Paper House", "Lupin"] and not r["movies"] and not r["anime"]
    assert r["matched"] == ["Discovery Channel"] and r["missed"] == [] and r["problem"] is None
    asked = sites["asked"]["discover"]
    assert {k for k, _ in asked} == {"tv"} and not sites["asked"]["anime"]
    # Only the American one, though ten countries have a Discovery.
    assert {q["with_networks"] for _, q in asked} == {"64"}
    n = len(world)
    assert n >= 10
    c.get("/categories?q=discovery shows", headers=AUTH)
    assert len(world) == n  # asked once
    # Series like these get few votes; a limit made for dramas would hide them.
    assert any(q["vote_count.gte"] == "1" for _, q in asked) and all("with_keywords" not in q for _, q in asked)


def test_a_decade_of_a_network(c, sites, world):  # noqa: F811
    r = c.get("/categories?q=90s Nick", headers=AUTH).json()
    assert r["matched"] == ["Nickelodeon", "1990-1999"]
    for _, q in sites["asked"]["discover"]:
        assert q["with_networks"] == "13"
        assert q["first_air_date.gte"] == "1990-01-01" and q["first_air_date.lte"] == "1999-12-31"


def test_two_networks_and_a_theme(c, sites, world):  # noqa: F811
    c.get("/categories?q=heist shows on hbo and showtime", headers=AUTH)
    asked = [q for _, q in sites["asked"]["discover"]]
    assert {q["with_networks"] for q in asked} == {"49", "67"}
    assert all(q["with_keywords"].startswith("10") for q in asked)


def test_anime_and_movies_of_a_network(c, sites, world):  # noqa: F811
    r = c.get("/categories?q=adult swim anime", headers=AUTH).json()
    assert [i["name"] for i in r["anime"]] == ["Lupin"] and not sites["asked"]["anime"]
    assert all(k == "tv" and q["with_networks"] for k, q in sites["asked"]["discover"])
    r = c.get("/categories?q=nickelodeon movies", headers=AUTH).json()
    assert r["movies"] == [] and r["problem"].startswith("Nickelodeon only works for shows")


def test_which_of_the_networks_with_a_name():
    net = networks.Network("Same", (1, 2, 3))

    def pick(countries, n=net):
        async def ask(path):
            i = int(path.rsplit("/", 1)[1])
            if countries[i] == "gone":
                raise httpx.HTTPStatusError("", request=httpx.Request("GET", "https://x"), response=httpx.Response(404))
            return {"origin_country": countries[i]}
        networks._from.clear()
        try:
            return asyncio.run(networks.numbers(n, ask))
        finally:
            networks._from.clear()

    assert pick({1: "DE", 2: "US", 3: ""}) == [2]
    assert pick({1: "US", 2: "gone", 3: "US"}) == [1, 3]
    assert pick({1: "DE", 2: "", 3: None}) == [2, 3]  # no country given
    assert pick({1: "DE", 2: "BR", 3: "MX"}) == []  # never another country's
    assert pick({1: "DE", 2: "GB", 3: "US"}, networks.Network("Same", (1, 2, 3), country="GB")) == [2]
    assert pick({7: "JP"}, networks.Network("Only", (7,))) == [7]
    assert pick({7: "gone"}, networks.Network("Only", (7,))) == []


def test_when_tmdb_does_not_answer(c, world, monkeypatch):  # noqa: F811
    async def down(*_):
        raise httpx.ConnectError("no")
    monkeypatch.setattr(browse, "_tmdb", down)
    r = c.post("/channels", headers=AUTH, json={"name": "D", "query": "Discovery Channel"})
    assert r.status_code == 409 and r.json()["detail"] == "Shows couldn't load: couldn't connect"
    assert not networks._from


def test_the_word_network_or_channel_is_not_a_theme(c, sites, world):  # noqa: F811
    # "zzzzs channel" must not turn into titles about channels.
    r = c.get("/categories?q=zzzzs channel", headers=AUTH).json()
    assert r["missed"] == ["zzzzs"] and r["unknown"] and not r["matched"] and not sites["asked"]["discover"]
    r = c.get("/categories?q=heist channel", headers=AUTH).json()
    assert r["matched"] == ["heist"] and r["missed"] == [] and r["shows"]


def test_a_channel_from_a_network_it_does_not_know(c, sites, world):  # noqa: F811
    for q in ("zzzzs", "zzzzs channel", "90s zzzzs"):
        r = c.post("/channels", headers=AUTH, json={"name": "Z", "query": q})
        assert r.status_code == 409 and 'called "zzzzs"' in r.json()["detail"], q
    assert c.get("/channels", headers=AUTH).json()["channels"] == []
    # Without a TMDB key that can't be said for sure.
    c.put("/settings/app", headers=AUTH, json={"data": {}})
    r = c.post("/channels", headers=AUTH, json={"name": "D", "query": "Discovery Channel"})
    assert r.status_code == 409 and "TMDB key" in r.json()["detail"]
    r = c.post("/channels", headers=AUTH, json={"name": "Z", "query": "zzzzs"})
    assert r.status_code == 409 and "called" not in r.json()["detail"]
