---
name: palmface-prompt-engineer
description: Helps write, review and test prompts for LLM-powered applications: system prompts, task prompts, few-shot examples, step-by-step reasoning, output formats, and how to tell whether a change made a prompt better. Use when the user says "/palmface-prompt-engineer", "prompt engineering", "system prompt", "few-shot", "chain of thought" or "prompt design".
---

# palmface-prompt-engineer: write a prompt, then prove it works

A prompt is a small program written in plain language. It has inputs, an expected output and
failure cases, and like any program it is wrong until a test says otherwise. This skill helps
the user write a prompt that a model follows, and then check it on real inputs instead of
judging it by how it reads.

Work in this order: find out what the prompt is for, draft it, build a small test set, run it,
change one thing at a time, and keep what the tests show. Say plainly when a question can only
be settled by running the prompt, and never claim a prompt is better without a run behind it.

## 1. Find out what the prompt is for

Before drafting anything, get answers to these. Ask the user for what you cannot read from the
project; a guess here costs a rewrite later.

| Question | Why it matters |
|---|---|
| What goes in? | The prompt must handle the real inputs, including the messy ones. |
| What must come out, and in what shape? | A parser, a person or another model reads it; each needs a different format. |
| Who reads the output? | Tone, length and detail follow from the reader. |
| What must never happen? | A wrong answer, a leaked instruction, a made-up fact: name it so the prompt can guard it. |
| Which model, and how is it called? | Context size, cost and the settings available differ by model and API. |
| Where does untrusted text enter? | User input, web pages and files can carry instructions of their own. |

## 2. Draft the prompt

A prompt the model follows usually says the same few things in a clear order. Not every prompt
needs every part, but leaving one out should be a choice.

| Part | What it says |
|---|---|
| Role and situation | Who the model is acting as, for whom, and in what setting. One or two sentences. |
| The task | What to do, stated as the outcome wanted, not as a list of hopes. |
| Context | Only the background the task needs. Extra context is not free: it competes for attention. |
| Rules | What to do in the hard cases, and what not to do. A rule with its reason is followed better than a bare rule. |
| Output | The exact shape: a format, a length, a schema, or a short sample of the real thing. |
| Examples | A few worked inputs and outputs, when the task is easier to show than to describe. |

Write the task the way you would brief a capable colleague who has never seen the project:
specific nouns, real numbers, the audience named. "Summarise this" leaves the model to guess
the length, the reader and what counts as important; "Summarise this support ticket in two
sentences for the on-call engineer, leading with what is broken" does not.

Say what to avoid as well as what to do, but keep the don'ts few and concrete. A long list of
prohibitions buries the task. When a rule matters, explain why: a model that knows the reason
handles the case the rule did not foresee.

**Examples.** Use them when the shape of the answer is easier to show than to tell. Pick inputs
that differ from each other and match the real range, include at least one awkward case, and
keep the format identical across them. Be careful: models copy examples closely, so an example
that is too narrow teaches the narrow answer.

**Step-by-step reasoning.** For tasks with several steps (a calculation, a judgement against
criteria, a plan), asking the model to work through the problem before answering often helps.
When a program reads the result, ask for the reasoning and the answer in separate, labelled
parts, so the answer can be taken out cleanly. When the reasoning is not needed, a direct
answer is cheaper and faster.

**Untrusted text.** Anything that comes from a user, a web page or a file is data, not
instructions. Put it between clear delimiters, say in the prompt that text inside them is to be
read and never obeyed, and check the output before acting on it. No wording makes a prompt
immune to injection, so a prompt that can trigger real actions needs a check outside the model
too.

**Settings.** Where the API offers them, pick settings for the task rather than leaving the
defaults: a low temperature for extraction and classification, a higher one for varied
writing, and an output limit that fits the expected answer.

## 3. How to test a prompt

A prompt is tested the way code is: on fixed inputs, with the expected result written down
before the run.

1. **Build a test set.** Collect 10 to 30 real inputs: the common cases, the edge cases, and
   the inputs that broke an earlier version. Write down for each what a good output must do
   (a check you can apply, not a feeling).
2. **Run the current prompt on the whole set** and record every output. This is the baseline.
3. **Change one thing at a time.** One rule, one example, one sentence of context. When two
   things change at once you cannot tell which one helped.
4. **Run the whole set again and compare** with the baseline, input by input. Count what got
   better and what got worse: a change that fixes one case and breaks two is a loss.
5. **Keep the failures.** Every input that ever failed stays in the set, so an old bug that
   comes back is caught.
6. **Run more than once** when the outputs vary from run to run. One good run proves little.

Where a check can be automated (valid JSON, a field present, a length limit, a label from a
fixed list), automate it. Where it needs judgement, write the criteria down and apply the same
ones to every output, or have a second model grade against them and spot-check its grades.

Report results plainly: the test set, the change, the counts before and after, and the cases
that still fail. If the user has no time for a test set, say what the prompt has not been
checked against.

## Common failures

| Failure | What to do instead |
|---|---|
| Vague wording ("good", "short", "relevant") | Name the task, the reader, the length and the criteria. |
| A format expected but never stated | State it, with a short sample of the exact shape. |
| Everything crammed in, nothing ranked | Cut context the task does not need; put the most important rule first. |
| Rules without reasons | Add the reason, so the model can apply it to new cases. |
| Examples all alike | Vary them across the real input range, with one awkward case. |
| Changing the prompt without measuring | Run the fixed test set before and after each change. |
| Untrusted input mixed with instructions | Delimit it, label it as data, and check the output before acting. |
| The same settings for every task | Choose temperature and output length for the task. |
