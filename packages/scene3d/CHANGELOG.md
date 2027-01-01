## Unreleased

* Scene raycasts (`Scene.raycast`, `raycastNode`, `raycastNodeAll`) search a dense mesh through a triangle tree built on its first cast, with the same hits as before. Casting at a 120,000 triangle model is about 25 times faster, and 50 times for the nearest hit alone.
