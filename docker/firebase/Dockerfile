# syntax=docker/dockerfile:1.7
FROM andreysenov/firebase-tools:13.30.0

WORKDIR /home/node

USER root
RUN mkdir -p /home/node/firebase /home/node/.cache /home/node/.config && \
    chown -R node:node /home/node
USER node

WORKDIR /home/node/firebase

COPY --chown=node:node firebase.json .firebaserc firestore.rules firestore.indexes.json ./
COPY --chown=node:node functions/package.json functions/tsconfig.json ./functions/
RUN cd functions && npm install
COPY --chown=node:node functions/src ./functions/src
RUN cd functions && npm run build

EXPOSE 4000 4400 4500 5001 8080

ENTRYPOINT ["firebase"]
CMD ["emulators:start", "--project=crier-local"]
