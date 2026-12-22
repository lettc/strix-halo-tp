"""Offline fixtures. Run only with solutions you have read and trust."""
import argparse
import copy
import random
import runpy
import sqlite3
from pathlib import Path


def python_cases():
    def r(sku="A", vendor="Z", price=7, stock=3):
        return dict(sku=sku, vendor=vendor, price=price, stock=stock)

    yield [], 1, 100
    yield [r()], 3, 21
    yield [r()], 3, 20
    yield [r(stock=1), r(vendor="B", stock=2)], 3, 99
    yield [r(price=0), r(stock=0)], 1, 0
    yield [r(), r(vendor="B"), r(vendor="A", price=9)], 2, 18
    yield [r("B"), r(), r("C", price=1), r()], 2, 50
    yield [r(price=2**54+1), r(vendor="X", price=2**54)], 2, 2**55
    rng=random.Random(395)
    for _ in range(92):
        yield [r(rng.choice("ABCDEF"), rng.choice("XYZA"), rng.randrange(20),
                 rng.randrange(8)) for _ in range(rng.randrange(32))], rng.randint(1,6), rng.randrange(95)


def test_python(fn):
    passed=0
    for items, qty, budget in python_cases():
        snapshot=copy.deepcopy(items)
        winners={}
        for row in items:
            cost=row["price"]*qty
            sku=row["sku"]
            if row["stock"]>=qty and cost<=budget:
                offer=(cost,row["vendor"])
                winners[sku]=min(offer,winners.get(sku,offer))
        expected=sorted(((s,v,p) for s,(p,v) in winners.items()),key=lambda x:(x[2],x[0]))
        result=fn(items,qty,budget)
        if result==expected and items==snapshot:
            passed+=1
    return passed


def test_sql(sql):
    db=sqlite3.connect(":memory:")
    db.executescript("""
        CREATE TABLE vendors(id INTEGER PRIMARY KEY);
        CREATE TABLE orders(id INTEGER PRIMARY KEY, vendor_id INTEGER, status TEXT);
        CREATE TABLE lines(order_id INTEGER, qty INTEGER, price INTEGER);
        CREATE TABLE shipments(order_id INTEGER, tracking TEXT);
    """)
    passed=0
    for count in (0,1,2,5):
        for paid in ('paid','cancelled'):
            db.executescript("""
                DELETE FROM vendors; DELETE FROM orders; DELETE FROM lines; DELETE FROM shipments;
                INSERT INTO vendors VALUES (9),(2),(1),(4);
                INSERT INTO orders VALUES (12,1,'paid'),(21,2,'paid'),(22,2,'pending'),(41,4,'paid');
                INSERT INTO lines VALUES (12,3,5),(11,1,10),(11,2,5),(21,5,2),(22,9,9);
                INSERT INTO shipments VALUES (12,'A'),(22,'B'),(41,'C');
            """)
            db.execute('INSERT INTO orders VALUES (11,1,?)',(paid,))
            db.executemany('INSERT INTO shipments VALUES (11,?)',[(str(k),) for k in range(count)])
            db.execute('PRAGMA query_only=ON')
            try:
                records=db.execute(sql).fetchmany(5)
            finally:
                db.execute('PRAGMA query_only=OFF')
            amount=35 if count and paid=='paid' else 15
            passed+=records==[(1,amount),(2,0),(4,0),(9,0)]
    db.close()
    return passed


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reviewed', action='store_true',required=True,
                        help='I have inspected both solutions and trust them. This is not a sandbox.')
    parser.add_argument('function_file',type=Path)
    parser.add_argument('query_file',type=Path)
    args=parser.parse_args()
    py=test_python(runpy.run_path(str(args.function_file))['select_quotes'])
    sql=test_sql(args.query_file.read_text(encoding='utf-8-sig'))
    print(f'Python {py}/100, SQLite {sql}/8')
    raise SystemExit(int(py!=100 or sql!=8))
