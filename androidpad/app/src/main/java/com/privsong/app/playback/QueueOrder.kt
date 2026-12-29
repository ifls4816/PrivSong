package com.privsong.app.playback

import kotlin.random.Random

// Shuffling puts the queue itself in another order, as in the other apps, so that what the list shows is
// what plays and 下一首播放 comes next. ExoPlayer's own shuffling keeps an order nobody sees.

/** The places of a queue of [size] songs in a random order, with the one at [first], if any, in front. */
internal fun shuffledOrder(size: Int, first: Int? = null, random: Random = Random): List<Int> =
    listOfNotNull(first) + (0 until size).filter { it != first }.shuffled(random)

/**
 * The places of [queue], given by song id, in the order [before] shuffling. A song that has left the queue
 * since is passed over, and those that came to it follow at the end.
 */
internal fun unshuffledOrder(queue: List<String>, before: List<String>): List<Int> {
    val places = HashMap<String, ArrayDeque<Int>>()
    queue.forEachIndexed { at, id -> places.getOrPut(id) { ArrayDeque() }.addLast(at) }
    val back = before.mapNotNull { places[it]?.removeFirstOrNull() }
    val known = back.toHashSet()
    return back + queue.indices.filter { it !in known }
}
