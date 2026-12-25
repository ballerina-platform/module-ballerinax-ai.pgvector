// Copyright (c) 2025 WSO2 LLC (http://www.wso2.com).
//
// WSO2 LLC. licenses this file to you under the Apache License,
// Version 2.0 (the "License"); you may not use this file except
// in compliance with the License.
// You may obtain a copy of the License at
//
// http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing,
// software distributed under the License is distributed on an
// "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
// KIND, either express or implied.  See the License for the
// specific language governing permissions and limitations
// under the License.

import ballerina/ai;
import ballerina/test;
import ballerina/uuid;
import ballerina/time;

string tableName = "dense_table_70";
string sparseTableName = "sparse_table_70";
string id = uuid:createRandomUuid();
string newId = uuid:createRandomUuid();
string host = "localhost";
string user = "postgres";
string password = "postgres";
string database = "vector_store";

VectorStore vectorStore = check new (
    host,
    user,
    password,
    database,
    tableName,
    configs = {
        vectorDimension: 1536
    }
);

VectorStore sparseVectorStore = check new (
    host,
    user,
    password,
    database,
    sparseTableName,
    configs = {
        embeddingType: ai:SPARSE,
        vectorDimension: 200
    }
);

final float[] vectorEmbedding = check generateEmbedding(1536);
final float[] sparseVectorEmbedding = check generateEmbedding(200);

time:Utc createdAt = time:utcNow(1);
string fileName = "test.txt";

function generateEmbedding(int dimension) returns float[]|error {
    float[] embedding = [];
    foreach int i in 1...dimension {
        embedding.push(check (i % 10).cloneWithType(float));
    }
    return embedding;
}

@test:Config {}
function testAddEntry() returns error? {
    ai:Error? result = vectorStore.add([
        {
            id,
            embedding: vectorEmbedding,
            chunk: {
                'type: "text",
                content: "This is a chunk",
                metadata: {
                    createdAt,
                    fileName
                }
            }
        }
    ]);
    test:assertTrue(result !is ai:Error);
}

@test:Config {}
function testAddSparseEntry() returns error? {
    ai:Error? result = sparseVectorStore.add([
        {
            id,
            embedding: {
                indices: [0, 2],
                values: sparseVectorEmbedding
            },
            chunk: {
                'type: "text",
                content: "This is a chunk",
                metadata: {
                    createdAt,
                    fileName
                }
            }
        }
    ]);
    test:assertTrue(result !is ai:Error);
}

@test:Config {
    dependsOn: [testAddEntry]
}
function testQueryEntries() returns error? {
    ai:VectorMatch[] query = check vectorStore.query({
        embedding: vectorEmbedding,
        filters: {
            filters: [
                {
                    'key: "createdAt",
                    operator: ai:EQUAL,
                    value: createdAt
                }
            ]
        }
    });
    test:assertEquals(query[0].similarityScore, 1.0);
}

@test:Config {
    dependsOn: [testAddSparseEntry]
}
function testQueryEntriesWithSparseEmbedding() returns error? {
    ai:VectorMatch[] query = check sparseVectorStore.query({
        embedding: {
            indices: [0, 2],
            values: sparseVectorEmbedding
        },
        topK: 1
    });
    test:assertEquals(query[0].similarityScore, 1.0);
}

@test:Config {
    dependsOn: [testAddEntry]
}
function testQueryEntriesWithoutEmbeddingsAndFilters() returns error? {
    _ = check vectorStore.add([
        {
            id: newId,
            embedding: vectorEmbedding,
            chunk: {
                'type: "text",
                content: "This is a chunk"
            }
        }
    ]);
    ai:VectorMatch[] query = check vectorStore.query({
        topK: 1
    });
    test:assertEquals(query[0].similarityScore, 0.0);
}

@test:Config {
    dependsOn: [testAddSparseEntry]
}
function testQueryEntriesWithFilters() returns error? {
    ai:VectorMatch[] query = check sparseVectorStore.query({
        topK: 1,
        filters: {
            filters: [
                {
                    'key: "createdAt",
                    operator: ai:EQUAL,
                    value: createdAt
                }
            ]
        }
    });
    test:assertEquals(query[0].similarityScore, 0.0);
}

@test:Config {
    dependsOn: [testAddEntry]
}
function testQueryEntriesWithFiltersForDenseEmbedding() returns error? {
    ai:VectorMatch[] query = check vectorStore.query({
        topK: 1,
        filters: {
            filters: [
                {
                    'key: "fileName",
                    operator: ai:EQUAL,
                    value: fileName
                },
                {
                    'key: "createdAt",
                    operator: ai:EQUAL,
                    value: createdAt
                }
            ]
        }
    });
    test:assertEquals(query[0].similarityScore, 0.0);
}

@test:Config {
    dependsOn: [testAddEntry]
}
function testQueryEntriesWithInvalidFilters() returns error? {
    ai:VectorMatch[] result = check vectorStore.query({
        topK: 1,
        filters: {
            filters: [
                {
                    'key: "invalidKey",
                    operator: ai:EQUAL,
                    value: "invalidValue"
                }
            ]
        }
    });
    test:assertEquals(result.length(), 0);
}

@test:Config {
    dependsOn: [testQueryEntries, testQueryEntriesWithFiltersForDenseEmbedding]
}
function testDeleteEntry() returns error? {
    ai:Error? delete = vectorStore.delete([id, newId]);
    test:assertTrue(delete !is ai:Error);

    delete = sparseVectorStore.delete(id);
    test:assertTrue(delete !is ai:Error);
}

@test:Config {
    dependsOn: [testDeleteEntry]
}
function testSqlInjectionThroughFilters() returns error? {
    string injectionId = uuid:createRandomUuid();
    string content = "'; DROP TABLE dense_table_70; -- SELECT * FROM users";
    check vectorStore.add([
        {
            id: injectionId,
            embedding: vectorEmbedding,
            chunk: {
                'type: "text",
                content,
                metadata: {fileName: "x' OR '1'='1"}
            }
        }
    ]);

    ai:VectorMatch[] result = check vectorStore.query({
        topK: 10,
        filters: {
            filters: [
                {
                    'key: "fileName",
                    operator: ai:EQUAL,
                    value: "invalid' OR '1'='1"
                }
            ]
        }
    });
    test:assertEquals(result.length(), 0);

    result = check vectorStore.query({
        topK: 10,
        filters: {
            filters: [
                {
                    'key: "fileName' IS NOT NULL OR '1'='1",
                    operator: ai:EQUAL,
                    value: "invalid"
                }
            ]
        }
    });
    test:assertEquals(result.length(), 0);

    // Values containing SQL fragments are stored and matched verbatim.
    result = check vectorStore.query({
        embedding: vectorEmbedding,
        topK: 10,
        filters: {
            filters: [
                {
                    'key: "fileName",
                    operator: ai:EQUAL,
                    value: "x' OR '1'='1"
                }
            ]
        }
    });
    test:assertEquals(result.length(), 1);
    test:assertEquals(result[0].id, injectionId);
    test:assertEquals(result[0].chunk.content, content);

    string unrelatedId = uuid:createRandomUuid();
    check vectorStore.add([
        {
            id: unrelatedId,
            embedding: vectorEmbedding,
            chunk: {
                'type: "text",
                content: "This is an unrelated chunk"
            }
        }
    ]);
    check vectorStore.delete([injectionId, "x') OR ('1'='1"]);
    result = check vectorStore.query({topK: -1});
    string?[] remaining = from ai:VectorMatch 'match in result select 'match.id;
    test:assertTrue(remaining.indexOf(injectionId) is (), "the injected row was not deleted");
    test:assertTrue(remaining.indexOf(unrelatedId) !is (), "an unrelated row was deleted");
    check vectorStore.delete(unrelatedId);
}

@test:Config {}
function testInvalidTableName() {
    VectorStore|ai:Error store = new (host, user, password, database, "vectors; DROP TABLE users");
    test:assertTrue(store is ai:Error);

    store = new (host, user, password, database, "taaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa");
    test:assertTrue(store is ai:Error);

    store = new (host, user, password, database, "taaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", configs = {vectorDimension: 3});
    test:assertTrue(store !is ai:Error);
}

@test:Config {}
function testQueryEntriesWithSparseEmbeddingAndFilters() returns error? {
    string matchingId = uuid:createRandomUuid();
    string otherId = uuid:createRandomUuid();
    check sparseVectorStore.add([
        {
            id: matchingId,
            embedding: {indices: [0, 2], values: [1.0, 2.0]},
            chunk: {'type: "text", content: "This is a matching chunk", metadata: {"group": matchingId}}
        },
        {
            id: otherId,
            embedding: {indices: [0, 2], values: [1.0, 2.0]},
            chunk: {'type: "text", content: "This is another chunk", metadata: {"group": otherId}}
        }
    ]);
    ai:VectorMatch[]|ai:Error result = sparseVectorStore.query({
        embedding: {indices: [0, 2], values: [1.0, 2.0]},
        topK: 10,
        filters: {
            filters: [
                {
                    'key: "group",
                    operator: ai:EQUAL,
                    value: matchingId
                }
            ]
        }
    });
    check sparseVectorStore.delete([matchingId, otherId]);
    ai:VectorMatch[] matches = check result;
    test:assertEquals(from ai:VectorMatch 'match in matches select 'match.id, [matchingId]);
}

@test:Config {}
function testQueryWithEmptyFilterGroups() {
    ai:MetadataFilters[] emptyGroups = [
        {filters: []},
        {condition: ai:OR, filters: []},
        {filters: [{condition: ai:OR, filters: []}]},
        {filters: [{'key: "fileName", operator: ai:EQUAL, value: fileName}, {condition: ai:OR, filters: []}]}
    ];
    foreach ai:MetadataFilters filters in emptyGroups {
        test:assertTrue(vectorStore.query({topK: 10, filters}) is ai:Error);
        test:assertTrue(vectorStore.query({embedding: vectorEmbedding, topK: 10, filters}) is ai:Error);
    }
}

@test:Config {}
function testQueryWithUnsupportedOperators() {
    ai:MetadataFilterOperator[] unsupportedOperators = [ai:IN, ai:NOT_IN];
    foreach ai:MetadataFilterOperator operator in unsupportedOperators {
        ai:VectorMatch[]|ai:Error result = vectorStore.query({
            topK: 10,
            filters: {
                filters: [
                    {
                        'key: "fileName",
                        operator,
                        value: [fileName]
                    }
                ]
            }
        });
        if result !is ai:Error {
            test:assertFail(string `expected an error for the '${operator}' operator`);
        }
        test:assertTrue((result.cause() ?: result).message().startsWith("unsupported metadata filter operator"));
    }
}
