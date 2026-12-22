// TableGlass test data for MongoDB. Run with mongosh against the test database.
// Safe to run again: it drops the database first.
// All values are fixed (nothing random), so tests can check exact results.
db.dropDatabase();

// A fixed, readable ObjectId for document number n of a collection.
function oid(prefix, n) {
    return new ObjectId(prefix + n.toString(16).padStart(24 - prefix.length, '0'));
}
function hours(start, n) {
    return new Date(new Date(start).getTime() + n * 3600 * 1000);
}

const countries = ['US', 'GB', 'DE', 'FR', 'JP', 'CN', 'BR', 'IN'];
const customers = [
    { name: 'Ada Lovelace', email: 'ada@example.com', country: 'GB', isActive: true, notes: 'First programmer' },
    { name: 'Zoë Müller', email: 'zoe@example.com', country: 'DE', isActive: true, notes: null },
    { name: '山田太郎', email: 'taro@example.com', country: 'JP', isActive: false, notes: '日本語のメモ' },
    { name: "Seán O'Brien", email: 'sean@example.com', country: 'IE', isActive: true, notes: 'Has an apostrophe' },
    { name: 'Émile "Quote" Dupont', email: 'emile@example.com', country: 'FR', isActive: true, notes: 'Line one\nLine two\tTab' },
];
for (let n = 6; n <= 200; n++) {
    const doc = { name: 'Customer ' + n, email: 'customer' + n + '@example.com', country: countries[n % 8], isActive: n % 7 !== 0 };
    // Every fifth customer has no "notes" field at all (not null: missing).
    if (n % 5 !== 0) doc.notes = 'Note for customer ' + n;
    customers.push(doc);
}
customers.forEach((c, i) => {
    c._id = oid('c0', i + 1);
    c.createdAt = hours('2026-01-01T09:00:00Z', i);
    c.address = { city: 'City ' + ((i % 10) + 1), zip: String(10000 + i), geo: { lat: (i % 90) + 0.5, lng: (i % 180) - 0.25 } };
});
db.customers.insertMany(customers);
db.customers.createIndex({ email: 1 }, { unique: true });
db.customers.createIndex({ country: 1, isActive: 1 });

const products = [];
for (let n = 1; n <= 50; n++) {
    products.push({
        _id: oid('b0', n),
        sku: 'SKU-' + String(n).padStart(4, '0'),
        name: 'Product ' + n,
        price: Decimal128.fromString((n * 3.25).toFixed(2)),
        inStock: NumberInt((n * 7) % 100),
        tags: n % 3 === 0 ? ['new', 'sale'] : n % 3 === 1 ? ['classic'] : [],
        attributes: n % 4 === 0 ? null : { color: ['red', 'green', 'blue'][n % 3], weightKg: n * 0.5, dimensions: { w: n, h: n * 2 } },
    });
}
db.products.insertMany(products);

const statuses = ['pending', 'paid', 'shipped', 'cancelled'];
const orders = [];
for (let n = 1; n <= 1000; n++) {
    const items = [];
    for (let k = 0; k < 1 + (n % 3); k++) {
        const product = 1 + ((n * 3 + k * 11) % 50);
        items.push({ productId: oid('b0', product), quantity: NumberInt(1 + ((n + k) % 5)), unitPrice: Decimal128.fromString((product * 3.25).toFixed(2)) });
    }
    orders.push({
        _id: oid('a0', n),
        customerId: oid('c0', 1 + ((n * 7) % 200)),
        status: statuses[n % 4],
        total: Decimal128.fromString((n * 12.5).toFixed(2)),
        placedAt: new Date(new Date('2026-03-01T00:00:00Z').getTime() + n * 37 * 60000),
        items: items,
    });
}
db.orders.insertMany(orders);
db.orders.createIndex({ customerId: 1, placedAt: -1 });

// One document per value type, plus documents shaped differently from each other.
db.all_types.insertMany([
    {
        _id: 1,
        cString: 'text value', cInt32: NumberInt(123456), cInt64: NumberLong('1234567890123'), cDouble: 2.718281828459045,
        cDecimal: Decimal128.fromString('12345.678900'), cBool: true, cNull: null,
        cDate: new Date('2026-12-22T13:45:30Z'), cObjectId: oid('f0', 1),
        cBinary: BinData(0, '3q2+7w=='), cUuid: UUID('a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11'),
        cRegex: /^ab+c$/i, cTimestamp: Timestamp({ t: 1798000000, i: 1 }),
        cArray: [1, 'two', { three: 3 }, [4, 5]], cObject: { a: 1, b: { c: [1, 2, 3] } },
        cMinKey: MinKey(), cMaxKey: MaxKey(),
    },
    { _id: 2, cString: '', cInt32: NumberInt(-2147483648), cInt64: NumberLong('9223372036854775807'), cDouble: -0.000001, cBool: false, cArray: [], cObject: {} },
    { _id: 'a string id', onlyThisDocumentHasThisField: true },
    { _id: oid('f0', 4), cString: 12345, cInt32: 'a string where others have a number' },
]);

db.createCollection('empty');

const batch = [];
for (let n = 1; n <= 100000; n++) {
    batch.push({ _id: n, groupId: n % 1000, amount: n * 1.5, label: 'row ' + n, createdAt: new Date(new Date('2026-01-01T00:00:00Z').getTime() + n * 1000) });
    if (batch.length === 10000) {
        db.big.insertMany(batch);
        batch.length = 0;
    }
}
db.big.createIndex({ groupId: 1 });

db.createView('active_customers', 'customers', [{ $match: { isActive: true } }, { $project: { name: 1, email: 1, country: 1 } }]);

// A second database, to test switching databases.
const other = db.getSiblingDB('tableglass_other');
other.dropDatabase();
other.notes.insertOne({ _id: 1, body: 'This collection lives in the second database.' });
