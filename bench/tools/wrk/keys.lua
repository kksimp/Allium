-- Row 17: a non-streamed chat request carrying one of 10,000 API keys, picked at random for each request.
math.randomseed(os.time())
local body = '{"model":"mock","max_tokens":8,"messages":[{"role":"user","content":"Hello"}]}'
request = function()
    local headers = {}
    headers["Content-Type"] = "application/json"
    headers["Authorization"] = string.format("Bearer sk-bench-key-%05d", math.random(0, 9999))
    return wrk.format("POST", nil, headers, body)
end
